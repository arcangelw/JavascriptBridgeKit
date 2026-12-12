"""从包根执行可独立选择的维护阶段，把本次命令与证据保存在独立目录。"""

import contextlib
import hashlib
import json
import os
import platform
import plistlib
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import verify_checks as checks


ROOT = Path(__file__).resolve().parents[1]
DEMO = "Examples/BridgeDemo/BridgeDemo.xcodeproj"
LIB = "JavascriptBridgeKit"
PROJECT = ["-project", DEMO, "-scheme", "BridgeDemo"]
PACKAGE = ["-scheme", LIB]
GENERIC = ["-destination", "generic/platform=iOS Simulator"]
WARNINGS = "SWIFT_TREAT_WARNINGS_AS_ERRORS=YES"
DEMO_MODULES = [LIB, "BridgeDemo", "BridgeDemoTests", "BridgeDemoUITests"]
MODERN = ["style", "web", "consumer", "ios", "package", "docs"]


class Failure(Exception):
    def __init__(self, code, log):
        self.code = code if code >= 0 else 128 - code
        self.log = log
        self.platform_unavailable = None
        super().__init__(f"退出码 {self.code}，日志 {log}")


class Run:
    def __init__(self):
        self.source = ROOT
        artifacts = ROOT / ".artifacts"
        artifacts.mkdir(exist_ok=True)
        self.path = Path(tempfile.mkdtemp(prefix="verify.", dir=artifacts))
        self.logs = self.path / "logs"
        self.logs.mkdir()
        self.demo_dd = self.path / "DemoDerivedData"
        self.package_dd = self.path / "PackageDerivedData"

    def note(self, message):
        print(message, flush=True)
        with (self.path / "environment.log").open("a") as output:
            print(message, file=output)

    def command(self, label, args, *, cwd=None, env=None, data=False, timeout=None):
        if cwd is None:
            cwd = self.source
        log = self.logs / (label + ".log")
        index = 1
        while log.exists():
            index += 1
            log = self.logs / f"{label}-{index}.log"
        args = [str(arg) for arg in args]
        self.note(f"{cwd} $ {shlex.join(args)} → {log}")
        with contextlib.ExitStack() as stack:
            output = stack.enter_context(log.open("w"))
            errors = stack.enter_context(log.with_suffix(".stderr.log").open("w")) if data else subprocess.STDOUT
            try:
                result = subprocess.run(args, cwd=cwd, env=env, stdout=output, stderr=errors, timeout=timeout)
                code = result.returncode if result.returncode >= 0 else 128 - result.returncode
            except subprocess.TimeoutExpired:
                code = 124
        if code:
            text = log.read_text(errors="replace")
            if data:
                text += log.with_suffix(".stderr.log").read_text(errors="replace")
            first = re.search(r"(?im)^.*(?:error:|Test Case .+ failed|XCTAssert.+failed).*$", text)
            if first:
                self.note(first.group(0))
            self.note("\n".join(text.splitlines()[-18:]))
            self.note(f"{log.name} 退出码 {code}")
            raise Failure(code, log)
        with (self.path / "environment.log").open("a") as output:
            print(f"{log.name} 退出码 0", file=output)
        return log

    def read(self, label, args, **options):
        return self.command(label, args, data=True, **options).read_text().strip()

    def environment(self, minimum=False):
        version = self.read("xcode", ["xcodebuild", "-version"])
        swift = self.read("swift", ["xcrun", "swift", "--version"])
        self.note(f"{version}\n{swift}\nDEVELOPER_DIR={os.getenv('DEVELOPER_DIR', '')}")
        if minimum:
            checks.require(version == "Xcode 16.0\nBuild version 16A242d"
                           and re.search(r"Apple Swift version 6\.0(?:[ .(]|$)", swift),
                           "最低门禁需要 Xcode 16.0 (16A242d) 和 Apple Swift 6.0，请指定 DEVELOPER_DIR")
        else:
            self.note("iOS Simulator SDK " + self.read("simulator-sdk", ["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"]))

    def manifest(self):
        checks.manifest(self.read("manifest", ["xcrun", "swift", "package", "dump-package"]))

    def style(self):
        self.command("format", ["Scripts/format-swift.sh", "--check"])
        self.manifest()
        version = self.read("xcodegen", ["xcodegen", "--version"])
        checks.require(version == "Version: 2.49.0", f"需要 XcodeGen 2.49.0，实际 {version}")
        stage = self.path / "generation" / LIB
        copy_package(stage, project=False)
        plist = Path(DEMO).parent / "Info.plist"
        (stage / plist).unlink(missing_ok=True)
        self.command("generate", ["xcodegen", "generate", "--spec", "Examples/BridgeDemo/project.yml"], cwd=stage)
        checks.require((stage / plist).read_bytes() == (ROOT / plist).read_bytes(), "Demo 场景清单与生成源不符")
        def inventory(directory):
            return {file.relative_to(directory): file.read_bytes() for file in directory.rglob("*")
                    if file.is_file() and not {"xcuserdata", ".DS_Store"}.intersection(file.parts)}
        actual, expected = inventory(stage / DEMO), inventory(ROOT / DEMO)
        differences = [str(path) for path in actual.keys() | expected.keys() if actual.get(path) != expected.get(path)]
        checks.require(not differences, f"生成工程存在差异：{differences}")

    def consumer(self):
        stage = Path(tempfile.mkdtemp(prefix="consumer.", dir=self.path)) / LIB
        copy_package(stage)
        env = dict(os.environ, PATH="/usr/bin:/bin:/usr/sbin:/sbin")
        checks.require(shutil.which("node", path=env["PATH"]) is None, "隔离消费环境中发现 Node")
        derived = stage / "DerivedData"
        checks.manifest(self.read("consumer-manifest", ["xcrun", "swift", "package", "dump-package"], cwd=stage, env=env))
        for configuration in ["Debug", "Release"]:
            text = self.read(f"settings-{configuration}", ["xcodebuild", "-project", DEMO, "-alltargets",
                             "-sdk", "iphonesimulator", "-configuration", configuration, "-showBuildSettings", "-json"],
                             cwd=stage, env=env)
            for target in DEMO_MODULES[1:]:
                checks.settings(text, target)
        log = self.command("consumer-build", ["xcodebuild", *PROJECT, *GENERIC, "-configuration", "Debug",
                           "-derivedDataPath", derived, WARNINGS, "build"], cwd=stage, env=env)
        checks.drivers(log, DEMO_MODULES[:2])
        app = derived / "Build/Products/Debug-iphonesimulator/BridgeDemo.app"
        info = plistlib.loads((app / "Info.plist").read_bytes())
        orientations = ["Portrait", "PortraitUpsideDown", "LandscapeLeft", "LandscapeRight"]
        checks.require(sorted(info.get("UISupportedInterfaceOrientations~ipad", []))
                       == sorted("UIInterfaceOrientation" + name for name in orientations)
                       and not info.get("UIRequiresFullScreen~ipad", info.get("UIRequiresFullScreen", False)),
                       "Demo 必须支持 iPad 四个方向并允许多任务")
        resources = list(app.rglob("bridge.js"))
        source = (ROOT / "Sources/JavascriptBridgeKit/Resources/bridge.js").read_bytes()
        checks.require(len(resources) == 1 and resources[0].read_bytes() == source, "App 中的唯一注入资源与源码不一致")
        for name in ("index.html", "shop.html", "denied.html"):
            copies = list(app.rglob(name))
            expected = ROOT / "Examples/BridgeDemo/App/Web" / name
            checks.require(len(copies) == 1 and copies[0].read_bytes() == expected.read_bytes(), f"离线资源不一致 {name}")
        checks.require(not (app / "WebAssets").exists(), "维护源不应打入应用")
        self.guide(derived, app.parent, env)
        self.note(f"无 Node 消费通过，bridge.js SHA-256 {hashlib.sha256(source).hexdigest()}")

    def guide(self, derived, products, env):
        directory = self.path / "GuideCheck"
        directory.mkdir()
        guide = (ROOT / "docs/agent-integration.md").read_text()
        blocks = re.findall(r"^```swift\n(.*?)^```$", guide, re.M | re.S)
        checks.require(len(blocks) == 2 and ".register(" in blocks[0] and ".call(" in blocks[0]
                       and "func makeHostBridge(" in blocks[1], "指南须包含双向回显和宿主工厂的完整 Swift 示例")
        sources = [directory / "ContentView.swift", directory / "Factory.swift"]
        for source, block in zip(sources, blocks):
            source.write_text(block)
        sdk = self.read("guide-sdk", ["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], env=env)
        compiler = ["xcrun", "--sdk", "iphonesimulator", "swiftc"]
        modes = {"nonisolated": []}
        if "-default-isolation" in self.read("guide-options", [*compiler, "-help"], env=env):
            modes = {name: ["-default-isolation", name] for name in ("nonisolated", "MainActor")}
        for mode, flags in modes.items():
            output = directory / mode
            output.mkdir()
            self.command(f"guide-{mode}", [*compiler, "-c", "-parse-as-library", "-module-name", "Guide",
                         "-swift-version", "6", "-strict-concurrency=complete", "-warnings-as-errors",
                         "-sdk", sdk, "-target", f"{platform.machine()}-apple-ios15.0-simulator",
                         "-module-cache-path", derived / "ModuleCache.noindex", "-I", products, *flags, *sources],
                         cwd=output, env=env)

    def docs(self):
        self.command("docbuild", ["xcodebuild", *PROJECT, *GENERIC, "-derivedDataPath", self.demo_dd, WARNINGS,
                                  "OTHER_DOCC_FLAGS=$(inherited) --warnings-as-errors", "docbuild"])
        checks.documentation(ROOT, self.demo_dd)

    def tests(self, stage, device, version):
        hosted = stage == "ios"
        scheme, derived = (PROJECT, self.demo_dd) if hosted else (PACKAGE, self.package_dd)
        bundle = self.path / ("BridgeDemo.xcresult" if hosted else "JavascriptBridgeKit.xcresult")
        self.note(f"结果包 {bundle}")
        with fixture(self, hosted) as env:
            log = self.command(stage, ["xcodebuild", *scheme, "-configuration", "Debug", "-derivedDataPath", derived,
                               "-destination", f"platform=iOS Simulator,id={device}", "-parallel-testing-enabled", "NO",
                               "-resultBundlePath", bundle, WARNINGS, "test"], env=env)
        checks.drivers(log, DEMO_MODULES if hosted else [LIB, LIB + "Tests"])
        summary, tree = [json.loads(self.read(stage + "-" + command, ["xcrun", "xcresulttool", "get", "test-results",
                             command, "--path", bundle])) for command in ("summary", "tests")]
        checks.results(self.source, stage, summary, tree, device, version)

    def minimum_preflight(self):
        command_failures = []
        validation_failures = []
        def probe(label, args, sdk=False):
            try:
                return self.command(label, args)
            except Failure as error:
                sdk_missing = sdk and re.search(r'SDK "(?:iphoneos|iphonesimulator)" cannot be located',
                                                error.log.read_text(), re.I)
                command_failures.append((error, bool(sdk_missing)))
                return None
        def read(label, args, sdk=False):
            log = probe(label, args, sdk)
            return log.read_text().strip() if log else ""
        sdks = read("sdks", ["xcodebuild", "-showsdks"])
        for sdk in ("iphoneos", "iphonesimulator"):
            path = read("sdk-" + sdk, ["xcrun", "--sdk", sdk, "--show-sdk-path"], sdk=True)
            version = read("version-" + sdk, ["xcrun", "--sdk", sdk, "--show-sdk-version"], sdk=True)
            if not re.search(rf"-sdk {sdk}18\.0\b", sdks) or version != "18.0" or not path or not Path(path).is_dir():
                log = self.logs / f"required-{sdk}.log"
                log.write_text(f"需要 {sdk}18.0 SDK，实际版本 {version}，路径 {path}\n")
                validation_failures.append((Failure(1, log), not version or not path))
        for scheme in (PROJECT, PACKAGE):
            label = "destinations-" + scheme[-1]
            log = probe(label, ["xcodebuild", *scheme, "-showdestinations"])
            if log is None:
                continue
            eligible = log.read_text().partition("Ineligible destinations")[0]
            if not re.search(r"platform:iOS Simulator,.*name:Any iOS Simulator Device", eligible):
                validation_failures.append((Failure(1, log), False))
        failures = command_failures + validation_failures
        if failures:
            explicit = {error for error, _ in failures if missing_platform(error)}
            related = explicit | {error for error, sdk_missing in failures if sdk_missing}
            failure = next((error for error, _ in command_failures if error not in related), failures[0][0])
            failure.platform_unavailable = bool(explicit) and all(error in related for error, _ in failures)
            raise failure

    def minimum_compiler(self):
        recovered = False
        def checked(operation):
            nonlocal recovered
            try:
                operation()
            except Failure as error:
                unavailable = error.platform_unavailable
                if recovered or not (missing_platform(error) if unavailable is None else unavailable):
                    raise
                recovered = True
                self.command("download-platform", ["xcodebuild", "-downloadPlatform", "iOS"], timeout=900)
                self.minimum_preflight()
                if operation != self.minimum_preflight:
                    operation()
        checked(self.minimum_preflight)
        self.manifest()
        checked(self.consumer)
        for scheme, modules, derived in [(PROJECT, DEMO_MODULES, self.demo_dd), (PACKAGE, [LIB, LIB + "Tests"], self.package_dd)]:
            def build():
                log = self.command("compile-" + scheme[-1], ["xcodebuild", *scheme, *GENERIC, "-derivedDataPath", derived,
                                   WARNINGS, "build-for-testing"])
                checks.drivers(log, modules)
            checked(build)


def missing_platform(error):
    text = error.log.read_text(errors="replace")
    stderr = error.log.with_suffix(".stderr.log")
    if stderr.exists():
        text += stderr.read_text(errors="replace")
    if re.search(r"(?m)^\s*(?:Swift(?:Driver\S*|Compile|EmitModule)|Compile\S*|Ld) ", text):
        return False
    missing = r"\biOS (?:18\.0 )?(?:is not installed|platform is not installed)\b"
    if not re.search(missing, text, re.I):
        return False
    errors = re.findall(r"(?im)^.*?\berror:\s*(.*)$", text)
    return all(re.search(missing, detail, re.I) or "Unable to find a destination matching" in detail
               for detail in errors)


def copy_package(stage, project=True):
    stage.mkdir(parents=True, exist_ok=True)
    shutil.copy(ROOT / "Package.swift", stage)
    excludes = ["xcuserdata", ".DS_Store", "DerivedData", ".build", ".swiftpm"]
    if not project:
        excludes.append("*.xcodeproj")
    for directory in ("Sources", "Tests", "Examples"):
        shutil.copytree(ROOT / directory, stage / directory, ignore=shutil.ignore_patterns(*excludes))


@contextlib.contextmanager
def simulator(run):
    raw = json.loads(run.read("devices", ["xcrun", "simctl", "list", "devices", "available", "--json"]))
    runtimes = json.loads(run.read("runtimes", ["xcrun", "simctl", "list", "runtimes", "--json"]))["runtimes"]
    requested, required = os.getenv("SIMULATOR_UDID"), os.getenv("REQUIRE_RUNTIME")
    candidates = []
    for runtime in runtimes:
        version = runtime["version"]
        if ".iOS-" not in runtime["identifier"] or (required and version != required):
            continue
        for item in raw["devices"].get(runtime["identifier"], []):
            if (requested and item["udid"].lower() != requested.lower()) or (not requested and not item["name"].startswith("iPhone")):
                continue
            if item["state"] in ("Booted", "Shutdown"):
                candidates.append((tuple(map(int, version.split("."))), item["state"] == "Booted", item["udid"], item, runtime))
    checks.require(candidates, f"没有满足条件的 iOS 模拟器：UDID={requested} runtime={required}")
    _, booted, device, item, runtime = max(candidates)
    version = runtime["version"]
    run.note(f"{item['name']} {device}，iOS {version} ({runtime['buildversion']})，初始状态 {item['state']}")
    with contextlib.ExitStack() as cleanup:
        owned = False
        def shutdown():
            if owned:
                run.command("shutdown", ["xcrun", "simctl", "shutdown", device])
        cleanup.push(guard_cleanup(run, shutdown))
        if not booted:
            previous_mask = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT, signal.SIGTERM})
            try:
                run.command("boot", ["xcrun", "simctl", "boot", device])
                owned = True
            finally:
                signal.pthread_sigmask(signal.SIG_SETMASK, previous_mask)
        run.command("bootstatus", ["xcrun", "simctl", "bootstatus", device])
        yield device, version


def guard_cleanup(run, release):
    def finish(error_type, _error, _traceback):
        try:
            release()
        except Exception as error:
            if error_type is None:
                raise
            run.note(f"清理失败：{error}")
        return False
    return finish


@contextlib.contextmanager
def fixture(run, hosted):
    env = dict(os.environ)
    if not hosted:
        yield env
        return
    log = run.logs / "fixture.log"
    with log.open("w") as output, contextlib.ExitStack() as cleanup:
        process = None
        def stop():
            if process is not None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                run.note(f"已回收回环 HTTPS fixture，PID {process.pid}")
        previous_mask = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT, signal.SIGTERM})
        try:
            directory = cleanup.enter_context(tempfile.TemporaryDirectory(prefix="bridge-https.", dir="/tmp"))
            metadata = Path(directory) / "fixture.json"
            cleanup.push(guard_cleanup(run, stop))
            process = subprocess.Popen([sys.executable, "Scripts/https-fixture.py", metadata], cwd=run.source,
                                       env=dict(env, TMPDIR=directory), stdout=output, stderr=subprocess.STDOUT)
        finally:
            signal.pthread_sigmask(signal.SIG_SETMASK, previous_mask)
        run.note(f"启动回环 HTTPS fixture，PID {process.pid}")
        deadline = time.monotonic() + 20
        while not metadata.exists():
            if process.poll() is not None or time.monotonic() >= deadline:
                failure = Failure(process.returncode or 1, log) if process.returncode is not None else Failure(124, log)
                reason = "进程提前退出" if process.returncode is not None else "等待元数据超时"
                run.note(f"回环 HTTPS fixture 启动失败（{reason}），{failure}")
                run.note("\n".join(log.read_text(errors="replace").splitlines()[-18:]))
                raise failure
            time.sleep(0.1)
        env["TEST_RUNNER_BRIDGE_TEST_HTTPS_FIXTURE_PATH"] = str(metadata)
        yield env


def main(stages):
    checks.require(all(stage in MODERN + ["minimum-compiler", "minimum-runtime"] for stage in stages),
                   "可选阶段：" + " ".join(MODERN + ["minimum-compiler", "minimum-runtime"]))
    checks.require(len(stages) == len(set(stages)), "同一运行中阶段不能重复")
    minimum = any(stage.startswith("minimum-") for stage in stages)
    checks.require(not minimum or len(stages) == 1, "最低门禁请单独运行")
    os.chdir(ROOT)
    os.environ.pop("TOOLCHAINS", None)
    os.environ["GIT_OPTIONAL_LOCKS"] = "0"
    run = Run()
    run.note(f"本次产物 {run.path}，主机 {platform.platform()}")
    if minimum or ((ROOT / ".git").exists() and shutil.which("git")):
        sha = run.read("candidate", ["git", "rev-parse", "HEAD"])
        status = run.read("worktree", ["git", "status", "--porcelain", "--untracked-files=all"])
        run.note(f"候选 {sha}，工作树{'有改动' if status else '干净'}")
    if minimum and not os.getenv("DEVELOPER_DIR"):
        os.environ["DEVELOPER_DIR"] = run.read("developer-dir", ["xcode-select", "-p"])
    if stages != ["web"]:
        run.environment(minimum)
    if not minimum:
        stages = [stage for stage in MODERN if stage in stages]
    release_runtime = stages == ["minimum-runtime"]
    with contextlib.ExitStack() as cleanup:
        if release_runtime:
            checks.require(not status and os.getenv("CANDIDATE_SHA", sha) == sha and os.getenv("SIMULATOR_UDID")
                           and os.getenv("REQUIRE_RUNTIME") == "15.0",
                           "最低系统需要干净且与审定 SHA 一致的工作树、设备 UDID 和 REQUIRE_RUNTIME=15.0")
            temporary = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="bridge-candidate.")))
            archive = temporary / "candidate.tar"
            run.command("candidate-archive", ["git", "archive", "--format=tar", "-o", archive, sha])
            run.source = temporary / LIB
            run.source.mkdir()
            run.command("candidate-extract", ["tar", "-xf", archive])
            run.minimum_preflight()
            stages = ["ios", "package"]
        selection = None
        for stage in stages:
            start = time.monotonic()
            if stage in ("ios", "package"):
                if selection is None:
                    selection = cleanup.enter_context(simulator(run))
                run.tests(stage, *selection)
            elif stage == "web":
                run.note(run.read("node", ["node", "--version"]) + " / npm " + run.read("npm", ["npm", "--version"]))
                run.command("demo-pages", ["node", "Scripts/demo-pages.mjs", "--check"])
                run.command("web", ["Scripts/verify-web.sh"], env=dict(os.environ, BRIDGE_WEB_ARTIFACTS=str(run.path)))
            elif stage == "minimum-compiler":
                run.minimum_compiler()
            else:
                getattr(run, stage)()
            run.note(f"{stage} 通过，用时 {time.monotonic() - start:.1f} 秒")
    if release_runtime:
        final_sha = run.read("final-sha", ["git", "rev-parse", "HEAD"], cwd=ROOT)
        final_status = run.read("final-worktree", ["git", "status", "--porcelain", "--untracked-files=all"], cwd=ROOT)
        checks.require(final_sha == sha and not final_status, "最低系统验证期间候选内容发生变化")
    run.note(f"验证完成 {run.path}")


if __name__ == "__main__":
    def interrupt(signum, _frame):
        raise SystemExit(128 + signum)
    for signum in (signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, interrupt)
    try:
        main(sys.argv[1:] or MODERN)
    except Failure as error:
        print(error, file=sys.stderr)
        sys.exit(error.code)
    except (ValueError, OSError, KeyError) as error:
        sys.exit(str(error))
