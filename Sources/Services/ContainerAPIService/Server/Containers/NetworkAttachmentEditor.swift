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

/// Edits the list of network attachments of a container.
///
/// The first attachment of a container carries its primary hostname, which is usually a fully
/// qualified name such as `foo.test.`, and every other attachment carries the container ID. The
/// edits keep that rule, so the order of the remaining attachments is never changed.
enum NetworkAttachmentEditor {
    /// Adds an attachment to the end of the list.
    ///
    /// The hostname of the new attachment is assigned here, and the hostname that the caller set is
    /// ignored. A container with no networks gets the new attachment as its first one, with the
    /// primary hostname.
    ///
    /// - Parameters:
    ///   - attachment: The attachment to add.
    ///   - networks: The current attachments of the container.
    ///   - containerId: The container ID.
    ///   - primaryHostname: The hostname that the first attachment of the container carries.
    /// - Returns: The new list of attachments.
    /// - Throws: `ContainerizationError` with code `.exists` if the container is already attached to the network.
    static func connect(
        _ attachment: AttachmentConfiguration,
        to networks: [AttachmentConfiguration],
        containerId: String,
        primaryHostname: String
    ) throws -> [AttachmentConfiguration] {
        guard !networks.contains(where: { $0.network == attachment.network }) else {
            throw ContainerizationError(
                .exists,
                message: "container \(containerId) is already connected to network \(attachment.network)"
            )
        }
        let hostname = networks.isEmpty ? primaryHostname : containerId
        return networks + [Self.attachment(attachment, hostname: hostname)]
    }

    /// Removes the attachment to a network.
    ///
    /// When the first attachment is removed, the next one becomes the first and takes its hostname.
    /// Removing the only attachment leaves the container with no networks, as `--network none` does.
    ///
    /// - Parameters:
    ///   - network: The ID of the network to remove.
    ///   - networks: The current attachments of the container.
    ///   - containerId: The container ID.
    /// - Returns: The new list of attachments.
    /// - Throws: `ContainerizationError` with code `.notFound` if the container is not attached to the network.
    static func disconnect(
        network: String,
        from networks: [AttachmentConfiguration],
        containerId: String
    ) throws -> [AttachmentConfiguration] {
        guard let index = networks.firstIndex(where: { $0.network == network }) else {
            throw ContainerizationError(
                .notFound,
                message: "container \(containerId) is not connected to network \(network)"
            )
        }
        var result = networks
        let removed = result.remove(at: index)
        if index == 0, let first = result.first {
            result[0] = Self.attachment(first, hostname: removed.options.hostname)
        }
        return result
    }

    private static func attachment(_ attachment: AttachmentConfiguration, hostname: String) -> AttachmentConfiguration {
        let options = attachment.options
        return AttachmentConfiguration(
            network: attachment.network,
            options: AttachmentOptions(hostname: hostname, macAddress: options.macAddress, mtu: options.mtu, aliases: options.aliases)
        )
    }
}
