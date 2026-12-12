import SwiftUI

struct ShopScreen: View {
    @ObservedObject var model: ShopScreenModel

    var body: some View {
        DemoPanel(page: DemoPanelState(host: model, title: "SwiftUI"))
    }
}

extension BridgeViewController {
    convenience init(shop: ShopScreenModel) {
        self.init(model: shop) { DemoPanelState(host: $0, title: "UIKit") }
    }
}
