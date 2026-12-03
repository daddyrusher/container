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

import ArgumentParser
import ContainerAPIClient
import ContainerizationError
import Foundation

extension Application {
    public struct NetworkConnect: AsyncLoggableCommand {
        public static let configuration = CommandConfiguration(
            commandName: "connect",
            abstract: "Connect a container to a network",
            discussion: """
                The container must not be running. The new network interface is added at the next start, \
                after the interfaces of the networks the container is already connected to.
                """
        )

        @Option(name: .customLong("alias"), help: "Add a DNS name for the container on the network; may be repeated")
        var aliases: [String] = []

        @Option(name: .customLong("mac-address"), help: "Set the MAC address of the interface (format: XX:XX:XX:XX:XX:XX)")
        var macAddress: String?

        @Option(name: .long, help: "Set the MTU of the interface (1280-65535, default: 1280)")
        var mtu: String?

        @OptionGroup
        public var logOptions: Flags.Logging

        @Argument(help: "Network name")
        var network: String

        @Argument(help: "Container ID")
        var container: String

        public init() {}

        public func run() async throws {
            let parsed = Parser.ParsedNetwork(
                name: network,
                macAddress: macAddress,
                mtu: try mtu.map { try Parser.networkMTU($0) },
                aliases: try aliases.map { try Parser.networkAlias($0) }
            )

            let builtinNetworkId = try await NetworkClient().builtin?.id
            if network != builtinNetworkId {
                guard #available(macOS 26, *) else {
                    throw ContainerizationError(.invalidArgument, message: "non-default network configuration requires macOS 26 or newer")
                }
            }

            let containerSystemConfig = try await ClientHealthCheck.loadContainerSystemConfig()
            // The API server assigns the hostname, so the attachment is built as a secondary one.
            let attachment = try Utility.attachmentConfiguration(
                containerId: container,
                network: parsed,
                isPrimary: false,
                dnsDomain: containerSystemConfig.dns.domain
            )
            try await ContainerClient().connectNetwork(id: container, attachment: attachment)
        }
    }
}
