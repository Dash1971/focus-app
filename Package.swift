// swift-tools-version: 6.0
import PackageDescription

// Foundation-only policies can be tested on a Mac without the iOS SDK.
let package = Package(
    name: "LockInCore",
    platforms: [.macOS(.v13)],
    products: [.library(name: "LockInCore", targets: ["LockInCore"])],
    targets: [
        .target(name: "LockInCore", path: "FocusApp/Core", exclude: ["Models.swift", "SharedStore.swift", "ShieldPolicy.swift", "BlockingController.swift", "TimekeeperController.swift"], sources: ["TimePolicy.swift", "LifeModels.swift", "TimekeeperModels.swift", "ClockModels.swift", "PushupGame.swift", "AccessPolicy.swift", "FlappyPolicy.swift", "HolidayCalendar.swift", "JapaneseHolidayData.swift"]),
        .testTarget(name: "LockInCoreTests", dependencies: ["LockInCore"], path: "FocusAppTests", exclude: ["SharedStoreTests.swift", "UpdateLayoutTests.swift"], sources: ["TimePolicyTests.swift", "LifeStoreTests.swift", "TimekeeperModelsTests.swift", "ClockModelsTests.swift", "PushupGameTests.swift", "AccessPolicyTests.swift", "FlappyPolicyTests.swift", "HolidayCalendarTests.swift"])
    ]
)
