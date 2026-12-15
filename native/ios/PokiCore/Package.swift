// swift-tools-version: 5.10
// PokiCore: the MCP server that runs on the phone. No UIKit or SwiftUI, so it builds and tests on Linux;
// what only iOS has (the keychain, ImageIO, the runner launcher) comes in through CoreHost.
import PackageDescription

let package = Package(
    name: "PokiCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PokiCore", targets: ["PokiCore"]),
        // The eight-module agent layer (Core, Routines, Screen, StateGraph, Humanize,
        // ActionReflector, MemoryPages, PiLoop) described in the README. Pure policy over
        // PokiCore: a `PokiDeviceDriver` (WDADriver.swift on PokiCore's Runner) and a
        // `PokiDecisionModel` are plugged in.
        .library(name: "PokiAgent", targets: ["PokiAgent"]),
    ],
    targets: [
        .target(name: "PokiCore"),
        .target(name: "PokiAgent", dependencies: ["PokiCore"]),
        .testTarget(name: "PokiCoreTests", dependencies: ["PokiCore"]),
        // Drives look/do against a real WebDriverAgent in the iOS Simulator (CI's simulator job).
        .executableTarget(name: "poki-sim-check", dependencies: ["PokiCore", "PokiAgent"]),
        // PokiCore on a Mac for an iOS Simulator, as a stdio MCP server that poki-mcp starts (#609).
        .executableTarget(name: "poki-core-mac", dependencies: ["PokiCore", "PokiAgent"]),
    ]
)
