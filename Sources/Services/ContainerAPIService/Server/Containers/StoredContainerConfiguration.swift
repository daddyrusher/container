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
import ContainerRuntimeClient
import ContainerizationError
import Foundation

/// Reads and changes the configuration that is stored for a container.
///
/// A container's configuration is stored in up to two files in its directory:
///
/// - `runtime-configuration.json`, written when the container is created. Until the first start it is
///   the only copy.
/// - The bundle's `config.json`, which the runtime helper creates from the first file on the first
///   start. From then on it is the copy that is read, and the runtime helper boots from it.
///
/// A change is written to every copy that exists, so the two never disagree.
enum StoredContainerConfiguration {
    /// Reads the configuration that the next start of the container will use.
    ///
    /// - Parameter path: The container's directory.
    /// - Returns: The configuration from the bundle if it has one, and otherwise from the runtime configuration.
    static func read(at path: URL) throws -> ContainerConfiguration {
        if let configuration = try? ContainerResource.Bundle(path: path).configuration {
            return configuration
        }
        let runtimeConfiguration = try RuntimeConfiguration.readRuntimeConfiguration(from: path)
        guard let configuration = runtimeConfiguration.containerConfiguration else {
            throw ContainerizationError(.internalError, message: "runtime configuration missing container configuration")
        }
        return configuration
    }

    /// Replaces the network attachments in every stored copy of the configuration.
    ///
    /// The bundle copy is written first, since it is the one that is read when both exist. If the
    /// runtime configuration cannot be written afterwards, the bundle copy is restored.
    ///
    /// - Parameters:
    ///   - networks: The new network attachments.
    ///   - path: The container's directory.
    /// - Throws: `ContainerizationError` with code `.notFound` if no configuration is stored at the path.
    static func setNetworks(_ networks: [AttachmentConfiguration], at path: URL) throws {
        let bundle = ContainerResource.Bundle(path: path)
        let bundleConfiguration = try? bundle.configuration
        let runtimeConfiguration = try? RuntimeConfiguration.readRuntimeConfiguration(from: path)

        guard bundleConfiguration != nil || runtimeConfiguration?.containerConfiguration != nil else {
            throw ContainerizationError(.notFound, message: "no stored container configuration at \(path.path)")
        }

        if var configuration = bundleConfiguration {
            configuration.networks = networks
            try bundle.set(configuration: configuration)
        }

        guard let runtimeConfiguration, var configuration = runtimeConfiguration.containerConfiguration else {
            return
        }
        configuration.networks = networks
        let updated = RuntimeConfiguration(
            path: path,
            initialFilesystem: runtimeConfiguration.initialFilesystem,
            kernel: runtimeConfiguration.kernel,
            containerConfiguration: configuration,
            containerRootFilesystem: runtimeConfiguration.containerRootFilesystem,
            options: runtimeConfiguration.options,
            runtimeData: runtimeConfiguration.runtimeData
        )
        do {
            try updated.writeRuntimeConfiguration()
        } catch {
            if let bundleConfiguration {
                try? bundle.set(configuration: bundleConfiguration)
            }
            throw error
        }
    }
}
