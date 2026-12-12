import SwiftUI
import WebKit

struct BridgeScreen: View {
    @ObservedObject private var session: DemoSession
    let title: String

    init(_ session: DemoSession, title: String) {
        self.session = session
        self.title = title
    }

    var body: some View {
        DemoPanel(page: DemoPanelState(session: session, title: title))
    }
}

private struct BrowserPane: UIViewRepresentable {
    let page: DemoPanelState
    @Binding var height: CGFloat

    func makeUIView(context: Context) -> DemoBrowser {
        let browser = DemoBrowser()
        browser.heightChanged = { [height = $height] value in height.wrappedValue = value }
        return browser
    }

    func updateUIView(_ browser: DemoBrowser, context: Context) {
        browser.display(page)
    }
}

struct DemoPanel: View {
    let page: DemoPanelState
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var editing: Bool
    @State private var browserHeight: CGFloat = 180
    @State private var expanded = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width - 64
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    native(width: width)
                    BrowserPane(page: page, height: $browserHeight)
                        .frame(height: browserHeight)
                    timeline
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Color(uiColor: .systemBackground))
        }
        .tint(Color(DemoStyle.accent))
    }

    private func native(width: CGFloat) -> some View {
        let columns = page.columns(width: width)
        return VStack(alignment: .leading, spacing: 12) {
            if typeSize.isAccessibilitySize || page.needsStackedHeading(width: width) {
                heading
                status
            } else {
                HStack(alignment: .firstTextBaseline) {
                    heading
                    Spacer(minLength: 8)
                    status
                }
            }
            if let hint = page.hint {
                Text(hint)
                    .font(.subheadline)
                    .foregroundColor(Color(page.failed ? DemoStyle.warning : DemoStyle.detail))
            }
            if let session = page.editable {
                TextField("原生输入", text: Binding(get: { session.input }, set: { session.input = $0 }))
                    .focused($editing)
                    .disableAutocorrection(true)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minHeight: 48)
                    .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("原生输入")
                    .accessibilityIdentifier("input.\(page.instance)")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                ForEach(page.controls) { control in
                    Button {
                        editing = false
                        page.webView.endEditing(true)
                        control.run()
                    } label: {
                        Text(control.title)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(PanelButtonStyle(primary: control.primary))
                    .disabled(!control.enabled)
                    .accessibilityIdentifier("action.\(control.id)")
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var heading: some View {
        Text(page.heading).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private var status: some View {
        Label(page.status, systemImage: page.statusSymbol)
            .font(.subheadline.weight(.semibold))
            .foregroundColor(Color(page.failed ? DemoStyle.warning : DemoStyle.accent))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(page.instance)，\(page.status)")
            .accessibilityIdentifier("status.\(page.instance)")
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                    Text(expanded ? "时间线" : "最近结果").multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .font(.headline)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(expanded ? "收起时间线" : "展开时间线")
            .accessibilityIdentifier("timeline.\(page.instance)")
            Text(page.entries.first ?? "等待首次操作")
                .accessibilityIdentifier("result.\(page.instance)")
            if expanded {
                ForEach(Array(page.entries.dropFirst().enumerated()), id: \.offset) { index, entry in
                    Divider()
                    Text(entry).accessibilityIdentifier("history.\(page.instance).\(index)")
                }
            }
        }
        .font(.subheadline.monospacedDigit())
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
    }
}

private struct PanelButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        let filled = primary && enabled
        let ink = enabled ? DemoStyle.accent : DemoStyle.detail
        let shape = RoundedRectangle(cornerRadius: 12)
        configuration.label
            .foregroundColor(Color(filled ? DemoStyle.onAccent : ink))
            .background(Color(filled ? DemoStyle.accent : .systemBackground), in: shape)
            .overlay(shape.strokeBorder(Color(ink), style: StrokeStyle(lineWidth: 1, dash: enabled ? [] : [4, 3])))
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
