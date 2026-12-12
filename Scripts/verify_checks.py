"""核对 SwiftPM、编译器、DocC 与 XCTest 实际生成的产物。"""

import json
import re
import shlex
import subprocess
from pathlib import Path
from urllib.parse import unquote, urlparse


def require(condition, message):
    if not condition:
        raise ValueError(message)


def manifest(text):
    package = json.loads(text)
    library = "JavascriptBridgeKit"
    targets = package["targets"]
    require(package["toolsVersion"]["_version"] == "6.0.0" and package["swiftLanguageVersions"] == ["6"],
            "清单需要 tools 6.0 和包级 Swift 6")
    require([(p["platformName"], p["version"]) for p in package["platforms"]] == [("ios", "15.0")],
            "清单部署目标异常")
    require(not package["dependencies"] and [(p["name"], p["targets"], list(p["type"])) for p in package["products"]]
            == [(library, [library], ["library"])], "包产品或依赖异常")
    require([(t["name"], t["type"]) for t in targets] == [(library, "regular"), (library + "Tests", "test")],
            "包 target 集合异常")
    resources = [["Resources/bridge.js"], ["Fixtures/v1.json", "Fixtures/ambiguous-envelopes.json",
                                          "Fixtures/call-generation.json", "Fixtures/control-fields.json"]]
    for target, paths in zip(targets, resources):
        require(not target["settings"] and sorted((r["path"], list(r["rule"])) for r in target["resources"])
                == sorted((path, ["copy"]) for path in paths), f'{target["name"]} 的资源或编译设置异常')


def drivers(log, modules):
    commands = {}
    for line in log.read_text().splitlines():
        if "builtin-SwiftDriver -- " not in line:
            continue
        args = shlex.split(line.partition("builtin-SwiftDriver -- ")[2])
        module = args[args.index("-module-name") + 1]
        if module not in modules:
            continue
        triple = args[args.index("-target") + 1]
        require(args[args.index("-swift-version") + 1] == "6" and "-warnings-as-errors" in args
                and re.fullmatch(r"[\w_]+-apple-ios15\.0(?:\.0)?-simulator", triple),
                f"{module} 编译参数异常，见 {log}")
        commands.setdefault(module, set()).add(triple)
    require(set(commands) == set(modules), f"缺少实际编译命令 {set(modules) - commands.keys()}，见 {log}")
    for module, triples in sorted(commands.items()):
        print(f"{module} Swift 6，警告即错误，{', '.join(sorted(triples))}，见 {log}")


def settings(text, target):
    matches = [item["buildSettings"] for item in json.loads(text) if item["target"] == target]
    require(matches and all(item["SWIFT_VERSION"] in ("6", "6.0") and item["IPHONEOS_DEPLOYMENT_TARGET"] == "15.0"
                            for item in matches), f"{target} 的语言或部署配置异常")


def documentation(root, derived):
    archive = list(derived.glob("Build/Products/*/JavascriptBridgeKit.doccarchive"))
    require(len(archive) == 1 and (archive[0] / "data/documentation/javascriptbridgekit.json").is_file(),
            "缺少已渲染的库 DocC 归档")
    symbols = {}
    for graph in derived.glob("Build/Intermediates.noindex/**/symbol-graph/swift/*/JavascriptBridgeKit.symbols.json"):
        for symbol in json.loads(graph.read_text())["symbols"]:
            uri = symbol.get("location", {}).get("uri", "")
            source = Path(unquote(urlparse(uri).path)).resolve()
            identifier = symbol["identifier"]["precise"]
            if (symbol["accessLevel"] in {"public", "open"} and "::SYNTHESIZED::" not in identifier
                    and source.is_relative_to(root / "Sources/JavascriptBridgeKit")):
                symbols[identifier] = symbol
    require(bool(symbols), "未找到当前库源码的显式公开符号")
    baseline = set((root / "Scripts/public-symbols.txt").read_text().splitlines())
    require(baseline <= symbols.keys(), f"原有公开符号缺失：{baseline - symbols.keys()}")
    overridable = set()
    for symbol in symbols.values():
        path = "/".join(symbol["pathComponents"])
        if symbol["accessLevel"] == "open" or any(part["spelling"] == "open" for part in symbol["declarationFragments"]):
            overridable.add(path)
        lines = [line["text"] for line in symbol.get("docComment", {}).get("lines", [])]
        require(lines and re.search(r"[\u3400-\u9fff]", lines[0]), f"{path} 缺少中文摘要")
        text = "\n".join(lines)
        signature = symbol.get("functionSignature", {})
        for parameter in signature.get("parameters", []):
            name = re.escape(parameter.get("internalName", parameter["name"]))
            require(re.search(rf"(?m)^\s*- (?:Parameter )?{name}:\s*\S", text), f"{path} 参数说明缺失：{name}")
        returns = "".join(part["spelling"] for part in signature.get("returns", []))
        if returns not in ("", "()", "Void"):
            require(re.search(r"(?m)^- Returns:\s*\S", text), f"{path} 缺少返回说明")
        if any(part["spelling"] == "throws" for part in symbol["declarationFragments"]):
            require(re.search(r"(?m)^- Throws:\s*\S", text), f"{path} 缺少抛错说明")
    navigation = "BridgeNavigationDelegate"
    required = {navigation, *(f"{navigation}/{name}" for name in [
        "webView(_:didStartProvisionalNavigation:)", "webView(_:didCommit:)", "webView(_:didFinish:)",
        "webView(_:didFailProvisionalNavigation:withError:)", "webView(_:didFail:withError:)",
        "webViewWebContentProcessDidTerminate(_:)"])}
    require(required <= overridable, f"缺少可覆写符号：{required - overridable}")
    print(f"{len(symbols)} 个显式公开符号文档通过，保留 {len(baseline)} 个原符号，核对 {len(required)} 个 open 声明；归档 {archive[0]}")


def discover(root, stage):
    folders = [root / "Tests"]
    if stage == "ios":
        folders += [root / "Examples/BridgeDemo" / name for name in ("Tests", "UITests")]
    files = sorted(path for folder in folders for path in folder.rglob("*.swift"))
    suites = {name for file in files for name in re.findall(r"\bclass\s+(\w+)\s*:\s*XCTestCase\b", file.read_text())}
    expected = set()
    for file in files:
        parsed = subprocess.check_output(["xcrun", "swiftc", "-frontend", "-dump-parse", file], text=True)
        suite = None
        for line in parsed.splitlines():
            if line.startswith("  (") and not line.startswith("   "):
                owner = re.match(r'^  \((?:class|extension)_decl\b.*?\] (?:unbound )?"(\w+)"', line)
                suite = owner[1] if owner else None
            method = re.match(r'^    \(func_decl\b.*?\] "(test\w+\(\))"', line)
            if suite in suites and method:
                identifier = f"{suite}/{method[1]}"
                require(identifier not in expected, f"重复的用例标识：{identifier}")
                expected.add(identifier)
    baseline = set((root / "Scripts/xctest-baseline.txt").read_text().splitlines())
    if stage == "package":
        baseline = {case for case in baseline if not case.startswith(("BrowserTests/", "DemoUITests/"))}
    require(baseline <= expected, f"原有用例标识缺失：{baseline - expected}")
    return expected


def results(root, stage, summary, tree, device, version):
    expected = discover(root, stage)
    if stage == "ios":
        require({"BrowserTests/testControlledHTTPSRedirects()", "BrowserTests/testRebuildDiscardsPreviousOperationResult()",
                 "BrowserTests/testFailedRebuildPreservesPendingEcho()"}
                <= expected, "缺少真实 HTTPS 或重建回归")
    configurations = summary["devicesAndConfigurations"]
    require(len(configurations) == 1 and configurations[0]["device"]["deviceId"].upper() == device.upper()
            and configurations[0]["device"]["osVersion"] == version
            and configurations[0]["device"]["platform"] == "iOS Simulator", "结果包实际设备或系统不匹配")
    observed = []
    pending = list(tree["testNodes"])
    while pending:
        node = pending.pop()
        pending.extend(node.get("children", []))
        if node["nodeType"] == "Test Case":
            require(node["result"] == "Passed", f"用例未通过：{node['nodeIdentifier']}")
            observed.append(node["nodeIdentifier"])
    actual = set(observed)
    require(len(observed) == len(expected) and actual == expected,
            f"用例标识不符，缺少 {sorted(expected - actual)}，额外 {sorted(actual - expected)}，重复 {len(observed) - len(actual)}")
    require(summary["result"] == "Passed" and summary["totalTestCount"] == summary["passedTests"] == len(expected)
            and summary["failedTests"] == summary["skippedTests"] == summary["expectedFailures"] == 0,
            f"测试结果异常，预期 {len(expected)} 项，总计 {summary['totalTestCount']} 项，失败 {summary.get('testFailures')}")
    print(f"iOS {version}，{device}，{len(observed)} 项通过，零失败、零跳过")
