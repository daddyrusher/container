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

import ContainerTestSupport
import Foundation
import Testing

/// Tests for `container network connect` and `container network disconnect`.
@Suite
struct TestCLINetworkConnect {
    private static let dnsPort = 2053

    /// Creates a stopped container that is not removed when it stops, unlike `doCreate`.
    private func createContainer(_ f: ContainerFixture, name: String, networks: [String] = []) throws {
        var args = ["create", "--name", name]
        for network in networks {
            args += ["--network", network]
        }
        args += [WarmupImage.alpine320.rawValue, "sleep", "infinity"]
        try f.run(args).check()
        f.addCleanup { try? f.doRemove(name, force: true) }
    }

    private func start(_ f: ContainerFixture, _ name: String) async throws {
        try f.doStart(name)
        try await f.waitForContainerRunning(name)
    }

    /// The network interfaces in the container, other than the loopback interface.
    private func interfaces(_ f: ContainerFixture, _ name: String) throws -> [String] {
        try f.doExec(name, cmd: ["ls", "/sys/class/net"])
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { $0 != "lo" }
            .sorted()
    }

    /// Asks the container DNS server for the A records of a name.
    private func resolve(_ name: String) throws -> [String] {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/dig")
        process.arguments = ["@127.0.0.1", "-p", "\(Self.dnsPort)", "+time=5", "+tries=1", "+short", name, "A"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.hasPrefix(";") }
    }

    private func expectResolves(_ f: ContainerFixture, _ name: String, to address: String, sourceLocation: SourceLocation = #_sourceLocation) async {
        var last = [String]()
        do {
            try await f.retry(attempts: 10) {
                last = (try? self.resolve(name)) ?? last
                return last == [address]
            }
        } catch {}
        #expect(last == [address], "answers for \(name)", sourceLocation: sourceLocation)
    }

    private func expectFailure(
        _ result: CommandResult, containing text: String, _ comment: Comment,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(result.status != 0, comment, sourceLocation: sourceLocation)
        #expect(result.error.contains(text), "\(comment): \(result.error)", sourceLocation: sourceLocation)
    }

    @available(macOS 26, *)
    @Test func testConnectStartAndDisconnect() async throws {
        try await ContainerFixture.with { f in
            let net = "\(f.testID)-net"
            let c = "\(f.testID)-c"
            let alias = "\(f.testID).connect.test"
            f.addCleanup { f.doNetworkDeleteIfExists(net) }

            try f.doNetworkCreate(net)
            try createContainer(f, name: c)
            let primaryHostname = try #require(try f.inspectContainer(c).configuration.networks.first?.options.hostname)

            // Connect a created container, and inspect shows the new attachment after the default one.
            try f.run(["network", "connect", "--alias", alias, "--mtu", "1500", net, c]).check()
            var configuration = try f.inspectContainer(c).configuration
            #expect(configuration.networks.map(\.network) == ["default", net])
            #expect(configuration.networks[0].options.hostname == primaryHostname)
            #expect(configuration.networks[1].options.hostname == c)
            #expect(configuration.networks[1].options.aliases == [alias])
            #expect(configuration.networks[1].options.mtu == 1500)

            expectFailure(try f.run(["network", "connect", net, c]), containing: "already connected", "a second connect to the same network should fail")
            expectFailure(try f.run(["network", "delete", net]), containing: "delete failed", "network delete should fail while a container is connected")

            // The container starts with both networks, and the alias resolves to the new interface.
            try await start(f, c)
            var container = try f.inspectContainer(c)
            #expect(container.networks.map(\.network) == ["default", net])
            #expect(try interfaces(f, c) == ["eth0", "eth1"])
            #expect(try f.doExec(c, cmd: ["cat", "/sys/class/net/eth1/mtu"]).trimmingCharacters(in: .whitespacesAndNewlines) == "1500")
            await expectResolves(f, alias, to: "\(container.networks[1].ipv4Address.address)")

            // Networks cannot change while the container runs.
            expectFailure(try f.run(["network", "disconnect", net, c]), containing: "stop it", "disconnect should fail while running")
            expectFailure(try f.run(["network", "connect", "default", c]), containing: "stop it", "connect should fail while running")

            // Disconnecting the first network moves the primary hostname to the next one.
            try f.doStop(c)
            try f.run(["network", "disconnect", "default", c]).check()
            configuration = try f.inspectContainer(c).configuration
            #expect(configuration.networks.map(\.network) == [net])
            #expect(configuration.networks[0].options.hostname == primaryHostname)
            #expect(configuration.networks[0].options.aliases == [alias])

            try await start(f, c)
            container = try f.inspectContainer(c)
            #expect(container.networks.map(\.network) == [net])
            #expect(try interfaces(f, c) == ["eth0"])

            // Disconnecting the last network leaves the container with no networks.
            try f.doStop(c)
            try f.run(["network", "disconnect", net, c]).check()
            #expect(try f.inspectContainer(c).configuration.networks.isEmpty)

            try await start(f, c)
            #expect(try f.inspectContainer(c).networks.isEmpty)
            #expect(try interfaces(f, c).isEmpty)

            // Once nothing is connected, the network can be deleted.
            try f.doStop(c)
            try f.doNetworkDelete(net)
        }
    }

    @available(macOS 26, *)
    @Test func testConnectToContainerWithNoNetworks() async throws {
        try await ContainerFixture.with { f in
            let net = "\(f.testID)-net"
            let c = "\(f.testID)-c"
            f.addCleanup { f.doNetworkDeleteIfExists(net) }

            try f.doNetworkCreate(net)
            try createContainer(f, name: c, networks: ["none"])
            #expect(try f.inspectContainer(c).configuration.networks.isEmpty)

            // The first network of a container with none carries the primary hostname.
            try f.run(["network", "connect", net, c]).check()
            let networks = try f.inspectContainer(c).configuration.networks
            #expect(networks.map(\.network) == [net])

            // It is the hostname that `create` gives the first network: compare the part after the ID.
            let reference = "\(f.testID)-ref"
            try createContainer(f, name: reference)
            let referenceHostname = try #require(try f.inspectContainer(reference).configuration.networks.first?.options.hostname)
            let hostname = try #require(networks.first?.options.hostname)
            #expect(hostname.hasPrefix(c))
            #expect(hostname.dropFirst(c.count) == referenceHostname.dropFirst(reference.count))

            try await start(f, c)
            #expect(try f.inspectContainer(c).networks.map(\.network) == [net])
            #expect(try interfaces(f, c) == ["eth0"])
            try f.doStop(c)
        }
    }

    @Test func testConnectAndDisconnectErrors() async throws {
        try await ContainerFixture.with { f in
            let c = "\(f.testID)-c"
            let missingNet = "\(f.testID)-missing"
            let missingContainer = "\(f.testID)-missing"
            try createContainer(f, name: c)

            expectFailure(try f.run(["network", "connect", missingNet, c]), containing: "no network", "connect to an unknown network should fail")
            expectFailure(try f.run(["network", "connect", "default", missingContainer]), containing: "not found", "connect of an unknown container should fail")
            expectFailure(try f.run(["network", "connect", "default", c]), containing: "already connected", "connect to an attached network should fail")
            expectFailure(try f.run(["network", "disconnect", missingNet, c]), containing: "not connected", "disconnect from an unattached network should fail")
            expectFailure(try f.run(["network", "disconnect", "default", missingContainer]), containing: "not found", "disconnect of an unknown container should fail")
            expectFailure(try f.run(["network", "connect", "--mtu", "100", "default", c]), containing: "invalid mtu", "connect with a bad MTU should fail")
            expectFailure(
                try f.run(["network", "connect", "--mac-address", "nope", "default", c]),
                containing: "invalid MAC address",
                "connect with a bad MAC address should fail"
            )

            // A failed connect leaves the container as it was.
            #expect(try f.inspectContainer(c).configuration.networks.map(\.network) == ["default"])
        }
    }
}
