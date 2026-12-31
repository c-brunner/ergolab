// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import CoreGraphics
import RealityKit
import simd
import ErgoLabKit

/// Turns the plain meshes of the kit into those of RealityKit. It holds what that depends on (the sun, the kind of light), so the work can be done on any thread:
/// a big mesh takes RealityKit up to some tenths of a second, which nobody may wait for.
struct MeshShaper: Sendable {
    /// `PlaygroundScene.shadowShare`, `surfacesLit`, the direction of the sun and the direction of the rows in a texture (`flipV`).
    var shadowShare: Float, surfacesLit: Bool, sun: SIMD3<Float>?, flipV: Bool

    /// A mesh that is wanted. The switches: see `descriptor`.
    struct Order: Sendable {
        var mesh: MeshData, name: String, shaded = false, facesSun = false, receives = false
        /// Trees: the coordinates belong to the material with leaves and bark (`PlantDetail`).
        var trees: [PlantDetail.Tree]?
        /// Directions along the surface, for the relief of walls.
        var hasTangents = false
        /// Vehicles, boats and the like: `figure` instead of `descriptor`.
        var isFigure = false
    }

    /// The meshes by their names, made on another thread. (Those that are empty or cannot be made are missing.)
    func make(_ orders: [Order], priority: TaskPriority = .utility) async -> [String: MeshResource] {
        let orders = orders.filter { !$0.mesh.isEmpty }
        guard !orders.isEmpty else { return [:] }
        return await Task.detached(priority: priority) {
            var made: [String: MeshResource] = [:]
            for order in orders { made[order.name] = try? await MeshResource(from: [shape(order)]) }
            return made
        }.value
    }

    func shape(_ order: Order) -> MeshDescriptor {
        if order.isFigure { return figure(order.mesh, name: order.name) }
        var d = descriptor(order.mesh, name: order.name, shaded: order.shaded, facesSun: order.facesSun, receives: order.receives)
        if let trees = order.trees { d.textureCoordinates = MeshBuffers.TextureCoordinates(PlantDetail.coordinates(order.mesh, trees: trees)) }
        if order.hasTangents {
            let sides = WallRelief.tangents(order.mesh)
            (d.tangents, d.bitangents) = (MeshBuffers.Tangents(sides.along), MeshBuffers.Tangents(sides.up))
        }
        return d
    }

    /// The texture coordinate of a place in a colour table, counted from its first row: RealityKit counts from the bottom of the image, like on
    /// the ground (`flipV`). Until 28 Dec 2026 this was missing, so everything had the colours of the last, darkest row.
    private func tableRow(_ v: Float) -> Float { flipV ? 1 - v : v }

    /// `shaded`: a mesh of the plant colour table, whose texture coordinates pick the row (the brightness) by the direction of the face.
    /// `receives`: a mesh of scenery that the sun lights by the direction of its faces and that shows shadows (`SunLight.facing`).
    /// `facesSun`: ground whose normals point at the sun while shadows are on (`PlaygroundScene.groundMaterial`).
    func descriptor(_ data: MeshData, name: String, shaded: Bool = false, facesSun: Bool = false, receives: Bool = false) -> MeshDescriptor {
        var d = MeshDescriptor(name: name)
        d.positions = MeshBuffers.Positions(data.positions)
        if facesSun, shadowShare > 0, let sun {
            d.normals = MeshBuffers.Normals([SIMD3<Float>](repeating: sun, count: data.positions.count))
        } else if receives, !shaded, shadowShare > 0, !surfacesLit, let sun {
            d.normals = MeshBuffers.Normals(data.normals.map { SunLight.facing(normal: $0, sun: sun) })
        } else if !data.normals.isEmpty { d.normals = MeshBuffers.Normals(data.normals) }
        if shaded, shadowShare > 0, let sun, data.normals.count == data.uvs.count {
            var uvs = data.uvs, normals = data.normals
            for index in uvs.indices {
                uvs[index].y = tableRow(receives ? 0.75 : 0.25)
                if receives, !surfacesLit { normals[index] = SunLight.facing(normal: normals[index], sun: sun) }
            }
            d.normals = MeshBuffers.Normals(normals)
            d.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        } else if shaded, data.normals.count == data.uvs.count {
            // Row 0 is the full colour: every face of a plant, rock or house uses it (no shading).
            let rows = Float(ObjectPalette.shadeRows)
            var uvs = data.uvs
            for index in uvs.indices { uvs[index].y = tableRow(0.5 / rows) }
            d.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        } else {
            d.textureCoordinates = MeshBuffers.TextureCoordinates(data.uvs)
        }
        d.primitives = .triangles(data.indices)
        return d
    }

    /// The cyclist, the runner and their parts: smooth surfaces whose texture coordinate (v) runs continuously with the direction of the face, so
    /// that the table of figure colours (one row per brightness) shades them softly.
    func figure(_ data: MeshData, name: String) -> MeshDescriptor {
        var d = MeshDescriptor(name: name)
        d.positions = MeshBuffers.Positions(data.positions)
        if !data.normals.isEmpty { d.normals = MeshBuffers.Normals(data.normals) }
        var uvs = data.uvs
        if data.normals.count == uvs.count {
            for index in uvs.indices { uvs[index].y = tableRow(ObjectPalette.shadeCoordinate(normal: data.normals[index])) }
        }
        d.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        d.primitives = .triangles(data.indices)
        return d
    }
}
