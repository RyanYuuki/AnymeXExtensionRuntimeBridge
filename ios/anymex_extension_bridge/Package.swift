// swift-tools-version: 5.9
import Foundation
import PackageDescription

let package = Package(
    name: "anymex_extension_bridge",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "anymex-extension-bridge", targets: ["anymex_extension_bridge"])
    ],
    dependencies: [],
    targets: [
        .binaryTarget(
            name: "OpenJDKRuntime",
            path: "Frameworks/ios-runtime-v1/OpenJDKRuntime.xcframework.zip"
        ),
        .binaryTarget(
            name: "TorrServerKit",
            url: "https://github.com/YouROK/TorrServer/releases/download/MatriX.146.1/TorrServer-ios-TorrServerKit.xcframework.zip",
            checksum: "20d0f1e705f72cc87209330570b058eb6368a8800a4ad7cc694802b11b9a2700"
        ),
        .binaryTarget(
            name: "ffmpegkit",
            url: "https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/9.1.1-min/ffmpegkit.xcframework.zip",
            checksum: "e19b6f19ea80640f806a889b45a33bea0ca15873fdd83692bb17133f40314a6e"
        ),
        .binaryTarget(
            name: "libavcodec",
            url: "https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/9.1.1-min/libavcodec.xcframework.zip",
            checksum: "52528e72b3832cf0d7898b9e84a634232997474fd43c8321cbe251101d37fc9a"
        ),
        .binaryTarget(
            name: "libavdevice",
            url: "https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/9.1.1-min/libavdevice.xcframework.zip",
            checksum: "2cf3605cbd3df8f0121917d201f4c776801856435b44200cbe06c7bb6b537fde"
        ),
        .binaryTarget(
            name: "libavfilter",
            url: "https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/9.1.1-min/libavfilter.xcframework.zip",
            checksum: "998dfca94cc5235f5442f0f4c4b1b32449886e2da4f0cbf8719bbe6a065c86e6"
        ),
        .binaryTarget(
            name: "libavformat",
            url: "https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/9.1.1-min/libavformat.xcframework.zip",
            checksum: "367ef9c02c9e3ee52f686a64a06f62b33592216b5c27c6e35470876225903bab"
        ),
        .binaryTarget(
            name: "libavutil",
            url: "https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/9.1.1-min/libavutil.xcframework.zip",
            checksum: "d3472c07ccd698340b823f26504a5cb732915e395e31e83706a87a863b064b48"
        ),
        .binaryTarget(
            name: "libswresample",
            url: "https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/9.1.1-min/libswresample.xcframework.zip",
            checksum: "42c35ac955f20c318e2e935e4d080664e2e74d3ac37394ee741667483f1f4429"
        ),
        .binaryTarget(
            name: "libswscale",
            url: "https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/9.1.1-min/libswscale.xcframework.zip",
            checksum: "0cddd9c953b862be740b4c284cabc616999847932a809685b87f875710dc38d7"
        ),
        .target(
            name: "anymex_embedded_jvm",
            dependencies: ["OpenJDKRuntime"],
            resources: [
                .copy("Runtime"),
            ],
            cSettings: [
                .headerSearchPath("include"),
                .headerSearchPath("jdk"),
            ]
        ),
        .target(
            name: "anymex_extension_bridge",
            dependencies: [
                "anymex_embedded_jvm",
                "TorrServerKit",
                "ffmpegkit",
                "libavcodec",
                "libavdevice",
                "libavfilter",
                "libavformat",
                "libavutil",
                "libswresample",
                "libswscale",
            ],
            resources: [
                .process("PrivacyInfo.xcprivacy"),
            ]
        ),
    ],
    cxxLanguageStandard: .gnucxx20
)
