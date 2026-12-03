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

import ContainerResource
import ContainerizationError
import ContainerizationExtras
import Testing

@testable import ContainerAPIService

struct NetworkAttachmentEditorTests {
    private static let id = "foo"
    private static let primary = "foo.test."

    private func attachment(_ network: String, hostname: String = id, aliases: [String] = [], mtu: UInt32? = 1280) -> AttachmentConfiguration {
        AttachmentConfiguration(network: network, options: AttachmentOptions(hostname: hostname, mtu: mtu, aliases: aliases))
    }

    private func expectError(_ code: ContainerizationError.Code, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("expected a \(code) error")
        } catch let error as ContainerizationError {
            #expect(error.code == code, "unexpected error: \(error)")
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    // MARK: - Connect

    @Test("Connect appends the attachment with the container ID as its hostname")
    func connectAppends() throws {
        let networks = [attachment("default", hostname: Self.primary)]
        let result = try NetworkAttachmentEditor.connect(
            attachment("backend", hostname: "ignored", aliases: ["db.test"], mtu: 1500),
            to: networks,
            containerId: Self.id,
            primaryHostname: Self.primary
        )

        #expect(result.map(\.network) == ["default", "backend"])
        #expect(result[0].options.hostname == Self.primary)
        #expect(result[1].options.hostname == Self.id)
        #expect(result[1].options.aliases == ["db.test"])
        #expect(result[1].options.mtu == 1500)
    }

    @Test("Connect keeps the MAC address of the attachment")
    func connectKeepsMACAddress() throws {
        let mac = try MACAddress("02:42:ac:11:00:02")
        let added = AttachmentConfiguration(network: "backend", options: AttachmentOptions(hostname: Self.id, macAddress: mac))
        let result = try NetworkAttachmentEditor.connect(
            added,
            to: [attachment("default", hostname: Self.primary)],
            containerId: Self.id,
            primaryHostname: Self.primary
        )

        #expect(result[1].options.macAddress == mac)
    }

    @Test("Connecting a container with no networks makes the attachment its first, with the primary hostname")
    func connectToEmpty() throws {
        let result = try NetworkAttachmentEditor.connect(
            attachment("backend"),
            to: [],
            containerId: Self.id,
            primaryHostname: Self.primary
        )

        #expect(result.count == 1)
        #expect(result[0].network == "backend")
        #expect(result[0].options.hostname == Self.primary)
    }

    @Test("Connecting to a network the container is already attached to is rejected")
    func connectDuplicate() {
        let networks = [attachment("default", hostname: Self.primary), attachment("backend")]
        expectError(.exists) {
            _ = try NetworkAttachmentEditor.connect(attachment("backend"), to: networks, containerId: Self.id, primaryHostname: Self.primary)
        }
    }

    // MARK: - Disconnect

    @Test("Disconnecting a later network keeps the order of the others")
    func disconnectMiddle() throws {
        let networks = [attachment("default", hostname: Self.primary), attachment("a"), attachment("b")]
        let result = try NetworkAttachmentEditor.disconnect(network: "a", from: networks, containerId: Self.id)

        #expect(result.map(\.network) == ["default", "b"])
        #expect(result[0].options.hostname == Self.primary)
        #expect(result[1].options.hostname == Self.id)
    }

    @Test("Disconnecting the first network moves its hostname to the next one")
    func disconnectFirstMovesHostname() throws {
        let networks = [
            attachment("default", hostname: Self.primary),
            attachment("a", aliases: ["api.test"], mtu: 1500),
            attachment("b"),
        ]
        let result = try NetworkAttachmentEditor.disconnect(network: "default", from: networks, containerId: Self.id)

        #expect(result.map(\.network) == ["a", "b"])
        #expect(result[0].options.hostname == Self.primary)
        #expect(result[0].options.aliases == ["api.test"])
        #expect(result[0].options.mtu == 1500)
        #expect(result[1].options.hostname == Self.id)
    }

    @Test("Disconnecting the last network leaves the container with no networks")
    func disconnectLast() throws {
        let result = try NetworkAttachmentEditor.disconnect(
            network: "default",
            from: [attachment("default", hostname: Self.primary)],
            containerId: Self.id
        )

        #expect(result.isEmpty)
    }

    @Test("Disconnecting from a network the container is not attached to is rejected")
    func disconnectMissing() {
        expectError(.notFound) {
            _ = try NetworkAttachmentEditor.disconnect(network: "backend", from: [attachment("default")], containerId: Self.id)
        }
        expectError(.notFound) {
            _ = try NetworkAttachmentEditor.disconnect(network: "default", from: [], containerId: Self.id)
        }
    }
}
