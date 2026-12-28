import Foundation

/// `isTestChangedFile` (packages/shared/src/changedFileKind.ts): tests and what supports them, by path alone.
public enum ChangedFileKind {
  public static func isTest(_ path: String) -> Bool {
    var segments = path.components(separatedBy: "/")
    let name = segments.removeLast()
    let folders = segments.map { $0.lowercased() }
    let inside = { (set: Set<String>) in folders.contains(where: set.contains) }
    if isGenerated(path) { return false }
    return mockName.finds(name) || dotnetSnapshotName.finds(name) || mockPrefix.finds(name) || jsTestSupport.finds(name)
      || jsCamelTestFixture.finds(name) || folders.contains(where: playwrightSnapshotDir.finds) || inside(mockDirs)
      || testName.finds(name) || classTestName.finds(name) || standaloneJsTest.finds(name) || inside(testDirs)
      || (inside(specDirs) && !specDocName.finds(name)) || segments.contains(where: dotnetTestDir.finds)
      || perlTestPath.finds(path) || gradleTestPath.finds(path) || xcodeTestPath.finds(path)
      || integrationTestPath.finds(path)
      || (cppFile.finds(name)
        && (cppUnittestName.finds(name) || folders.contains("unittests")
          || (cppClassTestName.finds(name) && folders.contains(where: cppClassTestDir.finds))))
  }

  /// The classifier's `generated`: lock files and what tools write.
  public static func isGenerated(_ path: String) -> Bool {
    var segments = path.components(separatedBy: "/")
    let name = segments.removeLast()
    return generatedFiles.contains(name.lowercased()) || generatedName.finds(name) || name == "wire_gen.go"
      || yarnDownloadPath.finds(path) || segments.contains { generatedDirs.contains($0.lowercased()) } || tapiocaRbiPath.finds(path)
  }

  private static func pattern(_ source: String) -> NSRegularExpression { try! NSRegularExpression(pattern: source) }

  private static let generatedName = pattern(#"(?i)(^zz_generated\.|\.generated\.|\.gen\.|\.(g|freezed)\.dart$|\.designer\.(cs|vb)$|\.g(\.i)?\.cs$|\.pb\.((gw|validate)\.)?go$|\.connect\.go$|_easyjson\.go$|\.sql\.go$|_templ\.go$|\.twirp\.go$|_generated\.(go|h|rs|swift|dart)$|\.(pb|grpc)\.swift$|\.pb(grpc|enum|json|server)?\.dart$|_pb2(_grpc)?\.pyi?$|_pb\.(js|ts|d\.ts|rb)$|\.pb-c\.[ch]$|\.pb\.(cc|h)$|\.tsbuildinfo$|\.min\.(js|css)$|\.([cm]?js|jsx|d\.[cm]?ts|css)\.map$)"#)
  private static let yarnDownloadPath = pattern(#"(^|\/)\.yarn\/(?:(?:releases|plugins)\/.+\.[cm]?js|sdks\/.+)$"#)
  private static let tapiocaRbiPath = pattern(#"(^|\/)sorbet\/rbi\/(?:gems|dsl|annotations)\/.+\.rbi$"#)
  private static let mockName = pattern(#"(?i)(\.snap$|\.(mocks?|fixtures?|stubs?|fakes?)\.[^.]+$|_(mocks?|fakes?)\.go$)"#)
  private static let dotnetSnapshotName = pattern(#"\.(approved|verified)\.(cs|csv|html|json|md|sql|txt|xml|ya?ml)$"#)
  private static let mockPrefix = pattern(#"^([Mm]ocks?|[Ff]ixtures?|[Ss]tubs?|[Ff]akes?)([-_.A-Z]|$)"#)
  private static let jsTestSupport = pattern(#"(?i)(?:(?:^|[._-])test[-_]?fixtures?|\.testkit)\.(?:[cm]?[jt]s|[jt]sx)$"#)
  private static let jsCamelTestFixture = pattern(#"TestFixtures?\.(?:[cm]?[jt]s|[jt]sx)$"#)
  private static let playwrightSnapshotDir = pattern(#"\.(?:test|spec)\.[cm]?[jt]sx?-snapshots$"#)
  private static let testName = pattern(#"(?i)(\.(test|spec|e2e|eval|stories)\.[^.]+$|\.(test|spec)-d\.[cm]?[jt]sx?$|\.(cy|story)\.[cm]?[jt]sx?$|_tests?\.[^.]+$|_spec\.(?!(mdx?|markdown|rst|adoc|txt)$)[^.]+$|^test_.+\.py$|^tests\.(py|rs)$|\.tftest\.(hcl|json)$|^conftest\.py$|^(vitest|jest)\.setup\.[^.]+$|^setupTests\.[cm]?[jt]sx?$|\.bats$|\.feature$|\.robot$|\.tests\.ps1$)"#)
  private static let classTestName = pattern(#"((Tests?|Spec)\.(java|kt|kts|scala|groovy|cs|fs|vb|php|swift|m)|Tests?\.mm)$"#)
  private static let standaloneJsTest = pattern(#"(?i)^(test|spec)\.([cm]?[jt]s|[jt]sx)$"#)
  private static let specDocName = pattern(#"(?i)\.(mdx?|markdown|rst|adoc)$"#)
  private static let dotnetTestDir = pattern(#"\.(?:[A-Z][A-Za-z0-9]*)?Tests?$"#)
  private static let perlTestPath = pattern(#"(^|\/)x?t\/(?:.+\/)?[^/]+\.t$"#)
  private static let gradleTestPath = pattern(#"(^|\/)src\/[a-z]\w*Test\/(?:(?:assets|groovy|java|kotlin|res|resources|scala)\/|AndroidManifest\.xml$)"#)
  private static let xcodeTestPath = pattern(#"[^/]Tests\/.*\.(?:swift|mm?|h|plist)$"#)
  private static let integrationTestPath = pattern(#"(?i)^(?:(?!generators\/)[^/]+\/)*(?:e2e-tests|integration[-_]tests?)\/"#)
  private static let cppFile = pattern(#"(?i)\.(cc|cpp|cxx|mm|h|hpp)$"#)
  private static let cppUnittestName = pattern(#"(?i)_unittests?\.[^.]+$"#)
  private static let cppClassTestName = pattern(#"Tests?\.(cc|cpp|cxx)$"#)
  private static let cppClassTestDir = pattern(#"^(ut|ft|unittests|localtests)_"#)

  private static let generatedFiles: Set<String> = [
    ".terraform.lock.hcl", "bun.lock", "bun.lockb", "cargo.lock", "composer.lock", "deno.lock", "flake.lock",
    "gemfile.lock", "generated-uniwind-default-theme-variables.json", "generated-uniwind-theme-names.json",
    "generated-uniwind-themes.css", "go.sum", "go.work.sum", "gradle.lockfile", "gradlew", "gradlew.bat",
    "lint-baseline.xml", "mix.lock", "module.bazel.lock", "mvnw", "mvnw.cmd", "next-env.d.ts",
    "npm-shrinkwrap.json", "package-lock.json", "package.resolved", "packages.lock.json", "pdm.lock",
    "pipfile.lock", "pixi.lock", "pnpm-lock.yaml", "podfile.lock", "poetry.lock", "pubspec.lock",
    "uniwind-types.d.ts", "uv.lock", "verification-metadata.xml", "worker-configuration.d.ts", "yarn.lock",
  ]
  private static let generatedDirs: Set<String> = [
    "__generated__", "_generated", "generated",
  ]
  private static let mockDirs: Set<String> = [
    "__fixtures__", "__image_snapshots__", "__mocks__", "__screenshots__", "__snapshots__", "fakes",
    "fixture", "fixtures", "mock", "mocks", "stubs", "testdata", "testfixtures",
  ]
  private static let testDirs: Set<String> = [
    "__tests__", "__test__", "cypress", "e2e", "evals", "test", "tests",
  ]
  private static let specDirs: Set<String> = [
    "spec", "specs",
  ]
}

extension NSRegularExpression {
  fileprivate func finds(_ text: String) -> Bool {
    firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
  }
}
