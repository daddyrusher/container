//===----------------------------------------------------------------------===//
// Copyright © 2026 Apple Inc. and the container project authors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//   https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//===----------------------------------------------------------------------===//

import ContainerPersistence
import ContainerPlugin
import ContainerResource
import ContainerRuntimeClient
import ContainerTestSupport
import Containerization
import ContainerizationError
import Foundation
import Logging
import Testing

@testable import ContainerAPIService

/// Tests of the parts of network connect and disconnect that need no running network or runtime helper.
struct ContainersServiceNetworkTests {
    enum Storage: CaseIterable, Sendable {
        /// Created and never started: only `runtime-configuration.json` exists.
        case runtimeConfigurationOnly
        /// Started before, with a bundle created from a runtime configuration: both files exist.
        case both
        /// Only the bundle's `config.json` exists.
        case bundleOnly
    }

    private static let runtimeName = "container-runtime-linux"
    private static let runtimeConfig = """
        abstract = "test runtime"

        [servicesConfig]
        loadAtBoot = false
        runAtLoad = false
        defaultArguments = []

        [[servicesConfig.services]]
        type = "runtime"
        """

    private let log = Logger(label: "test")

    private static func installRuntime(appRoot: URL) throws -> URL {
        let plugins = appRoot.appendingPathComponent("plugins")
        let bin = plugins.appendingPathComponent(runtimeName).appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try runtimeConfig.write(
            to: plugins.appendingPathComponent(runtimeName).appendingPathComponent("config.toml"),
            atomically: true,
            encoding: .utf8
        )
        let binary = bin.appendingPathComponent(runtimeName)
        try "#!/bin/sh\n".write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return plugins
    }

    private static func attachment(_ network: String, hostname: String) -> AttachmentConfiguration {
        AttachmentConfiguration(network: network, options: AttachmentOptions(hostname: hostname, mtu: 1280))
    }

    private static func configuration(id: String, networks: [AttachmentConfiguration]) -> ContainerConfiguration {
        let image = ImageDescription(
            reference: "docker.io/library/alpine:latest",
            descriptor: .init(
                mediaType: "application/vnd.oci.image.manifest.v1+json",
                digest: "sha256:" + String(repeating: "0", count: 64),
                size: 0
            )
        )
        let process = ProcessConfiguration(
            executable: "/bin/sh",
            arguments: [],
            environment: [],
            workingDirectory: "/",
            terminal: false,
            user: .id(uid: 0, gid: 0),
            supplementalGroups: [],
            rlimits: []
        )
        var configuration = ContainerConfiguration(id: id, image: image, process: process)
        configuration.networks = networks
        return configuration
    }

    /// Writes the stored configuration of a container the way `create` and the first start do.
    private static func store(_ configuration: ContainerConfiguration, at path: URL, storage: Storage) throws {
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        if storage != .bundleOnly {
            try RuntimeConfiguration(
                path: path,
                initialFilesystem: .virtiofs(source: "/path/to/initfs", destination: "/", options: ["ro"]),
                kernel: Kernel(path: URL(fileURLWithPath: "/path/to/kernel"), platform: .linuxArm),
                containerConfiguration: configuration,
                options: .default
            ).writeRuntimeConfiguration()
        }
        if storage != .runtimeConfigurationOnly {
            try ContainerResource.Bundle(path: path).set(configuration: configuration)
        }
    }

    private static func storedNetworks(at path: URL) throws -> (bundle: [String]?, runtime: [String]?) {
        let bundle = try? ContainerResource.Bundle(path: path).configuration.networks.map(\.network)
        let runtime = try? RuntimeConfiguration.readRuntimeConfiguration(from: path).containerConfiguration?.networks.map(\.network)
        return (bundle, runtime)
    }

    private func makeService(appRoot: URL) async throws -> ContainersService {
        let pluginLoader = try PluginLoader(
            appRoot: appRoot,
            installRoot: appRoot,
            logRoot: nil,
            pluginDirectories: [Self.installRuntime(appRoot: appRoot)],
            pluginFactories: [DefaultPluginFactory(logger: log)]
        )
        return try await ContainersService(
            appRoot: appRoot,
            pluginLoader: pluginLoader,
            containerSystemConfig: ContainerSystemConfig(),
            log: log
        )
    }

    private func expectError(_ code: ContainerizationError.Code, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected a \(code) error")
        } catch let error as ContainerizationError {
            #expect(error.code == code, "unexpected error: \(error)")
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    // MARK: - Stored configuration

    @Test("Setting the networks updates every stored copy", arguments: [Storage.runtimeConfigurationOnly, .both, .bundleOnly])
    func setNetworksUpdatesEveryCopy(storage: Storage) throws {
        try withTemporaryDirectory { path in
            let original = Self.configuration(id: "foo", networks: [Self.attachment("default", hostname: "foo.test.")])
            try Self.store(original, at: path, storage: storage)

            let networks = [Self.attachment("default", hostname: "foo.test."), Self.attachment("backend", hostname: "foo")]
            try StoredContainerConfiguration.setNetworks(networks, at: path)

            let stored = try Self.storedNetworks(at: path)
            #expect(stored.bundle == (storage == .runtimeConfigurationOnly ? nil : ["default", "backend"]))
            #expect(stored.runtime == (storage == .bundleOnly ? nil : ["default", "backend"]))
            #expect(try StoredContainerConfiguration.read(at: path).networks.map(\.network) == ["default", "backend"])
        }
    }

    @Test("Setting the networks keeps the rest of the runtime configuration")
    func setNetworksKeepsRuntimeConfiguration() throws {
        try withTemporaryDirectory { path in
            let original = Self.configuration(id: "foo", networks: [Self.attachment("default", hostname: "foo.test.")])
            try Self.store(original, at: path, storage: .runtimeConfigurationOnly)

            try StoredContainerConfiguration.setNetworks([], at: path)

            let runtime = try RuntimeConfiguration.readRuntimeConfiguration(from: path)
            #expect(runtime.kernel.path.path == "/path/to/kernel")
            #expect(runtime.options != nil)
            #expect(runtime.containerConfiguration?.id == "foo")
            #expect(runtime.containerConfiguration?.networks.isEmpty == true)
        }
    }

    @Test("The bundle copy is the one that is read when both exist")
    func readPrefersBundle() throws {
        try withTemporaryDirectory { path in
            try Self.store(Self.configuration(id: "foo", networks: []), at: path, storage: .runtimeConfigurationOnly)
            try ContainerResource.Bundle(path: path).set(
                configuration: Self.configuration(id: "foo", networks: [Self.attachment("default", hostname: "foo")])
            )

            #expect(try StoredContainerConfiguration.read(at: path).networks.map(\.network) == ["default"])
        }
    }

    @Test("Setting the networks with no stored configuration fails")
    func setNetworksWithoutConfiguration() throws {
        try withTemporaryDirectory { path in
            #expect {
                try StoredContainerConfiguration.setNetworks([], at: path)
            } throws: { error in
                (error as? ContainerizationError)?.code == .notFound
            }
        }
    }

    // MARK: - Service

    @Test("Disconnecting the first network moves the hostname and updates the snapshot and the stored copies")
    func disconnectFirstNetwork() async throws {
        try await TemporaryStorage.withTempDir { root in
            let appRoot = URL(fileURLWithPath: root.string)
            let path = appRoot.appendingPathComponent("containers").appendingPathComponent("foo")
            let networks = [Self.attachment("default", hostname: "foo.test."), Self.attachment("backend", hostname: "foo")]
            try Self.store(Self.configuration(id: "foo", networks: networks), at: path, storage: .both)
            let service = try await makeService(appRoot: appRoot)

            try await service.disconnectNetwork(id: "foo", network: "default")

            let snapshot = try #require(try await service.list().first { $0.id == "foo" })
            #expect(snapshot.configuration.networks.map(\.network) == ["backend"])
            #expect(snapshot.configuration.networks.first?.options.hostname == "foo.test.")
            let stored = try Self.storedNetworks(at: path)
            #expect(stored.bundle == ["backend"])
            #expect(stored.runtime == ["backend"])
            #expect(try StoredContainerConfiguration.read(at: path).networks.first?.options.hostname == "foo.test.")
        }
    }

    @Test("Disconnecting the last network leaves the container with no networks")
    func disconnectLastNetwork() async throws {
        try await TemporaryStorage.withTempDir { root in
            let appRoot = URL(fileURLWithPath: root.string)
            let path = appRoot.appendingPathComponent("containers").appendingPathComponent("foo")
            try Self.store(
                Self.configuration(id: "foo", networks: [Self.attachment("default", hostname: "foo.test.")]),
                at: path,
                storage: .bundleOnly
            )
            let service = try await makeService(appRoot: appRoot)

            try await service.disconnectNetwork(id: "foo", network: "default")

            let snapshot = try #require(try await service.list().first { $0.id == "foo" })
            #expect(snapshot.configuration.networks.isEmpty)
            #expect(try Self.storedNetworks(at: path).bundle == [])
        }
    }

    @Test("Disconnect fails for an unknown container or a network the container is not attached to")
    func disconnectErrors() async throws {
        try await TemporaryStorage.withTempDir { root in
            let appRoot = URL(fileURLWithPath: root.string)
            let path = appRoot.appendingPathComponent("containers").appendingPathComponent("foo")
            try Self.store(
                Self.configuration(id: "foo", networks: [Self.attachment("default", hostname: "foo.test.")]),
                at: path,
                storage: .both
            )
            let service = try await makeService(appRoot: appRoot)

            await expectError(.notFound) {
                try await service.disconnectNetwork(id: "bar", network: "default")
            }
            await expectError(.notFound) {
                try await service.disconnectNetwork(id: "foo", network: "backend")
            }
            #expect(try Self.storedNetworks(at: path).bundle == ["default"])
        }
    }

    @Test("Connect fails for an unknown container")
    func connectUnknownContainer() async throws {
        try await TemporaryStorage.withTempDir { root in
            let service = try await makeService(appRoot: URL(fileURLWithPath: root.string))

            await expectError(.notFound) {
                try await service.connectNetwork(id: "bar", attachment: Self.attachment("default", hostname: "bar"))
            }
        }
    }

    @discardableResult
    private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("network-edit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: path) }
        return try body(path)
    }
}
