load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

swift_library(
    name = "Redact",
    module_name = "Redact",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/AsyncDisplayKit",
        "//submodules/Display",
    ],
    visibility = [
        "//visibility:public",
    ],
)
