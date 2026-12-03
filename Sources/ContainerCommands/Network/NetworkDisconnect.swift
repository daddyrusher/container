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
import Foundation

extension Application {
    public struct NetworkDisconnect: AsyncLoggableCommand {
        public static let configuration = CommandConfiguration(
            commandName: "disconnect",
            abstract: "Disconnect a container from a network",
            discussion: """
                The container must not be running. The network interface is removed at the next start. \
                A container may be disconnected from all of its networks.
                """
        )

        @OptionGroup
        public var logOptions: Flags.Logging

        @Argument(help: "Network name")
        var network: String

        @Argument(help: "Container ID")
        var container: String

        public init() {}

        public func run() async throws {
            try await ContainerClient().disconnectNetwork(id: container, network: network)
        }
    }
}
