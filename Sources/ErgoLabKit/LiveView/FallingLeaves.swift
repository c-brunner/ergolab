// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Leaves that fall from the broadleaf trees in autumn: the same block of air as for rain and snow (`PrecipitationMesh.tileOrigins`), but only the
/// columns of it that have such a tree close by are shown. Every leaf swings and turns over in its material.
public enum FallingLeaves {
    /// Metres a second, and leaves in one tile of 16 x 10 x 16 m.
    public static let fallSpeed: Float = 0.85
    static let count = 26
    /// From the middle of a leaf to its corners (m).
    static let size: Float = 0.085
    /// How far from the edge of a column a tree may stand (m).
    static let reach: Float = 5

    /// Two triangles for each leaf. The normal is the way from the middle to the corner, `uv.x` the colour in the palette, `uv.y` a number of its own.
    public static func mesh(seed: UInt64 = 17) -> MeshData {
        var mesh = MeshData(), random = DeterministicRandom(seed: seed)
        for _ in 0..<count {
            let middle = SIMD3(Float(random.unit()) * PrecipitationMesh.tileSize, Float(random.unit()) * PrecipitationMesh.tileHeight, Float(random.unit()) * PrecipitationMesh.tileSize)
            let turn = Float(random.unit()) * 2 * .pi, own = Float(random.unit()), colour = random.unit() < 0.5 ? ObjectPalette.Index.leaf : ObjectPalette.Index.leafLight
            let base = UInt32(mesh.positions.count), u = ObjectPalette.uv(colour).x
            // (Longer than wide: the corners of a flat rectangle.)
            let corners: [Float] = [0.55, Float.pi - 0.55, Float.pi + 0.55, -0.55]
            for angle in corners {
                let out = SIMD3<Float>(cos(angle + turn), 0, sin(angle + turn))
                mesh.positions.append(middle + out * size)
                mesh.normals.append(out)
                mesh.uvs.append(SIMD2(u, own))
            }
            mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return mesh
    }

    /// Which of the tiles have a tree close by. `trees`: the feet of the broadleaf trees.
    public static func shown(origins: [SIMD3<Float>], trees: [SIMD3<Float>]) -> [Bool] {
        let half = PrecipitationMesh.tileSize / 2
        return origins.map { origin in
            trees.contains { tree in
                abs(tree.x - origin.x - half) < half + reach && abs(tree.z - origin.z - half) < half + reach
                    && origin.y < tree.y + 12 && origin.y + PrecipitationMesh.tileHeight > tree.y
            }
        }
    }
}

/// The material of the leaves: their colours, and the swinging and turning. A graph of shader nodes as USD text, like `GrassGraph`.
public enum LeafGraph {
    public static let materialPath = "/Root/Leaves"
    /// The value that the app sets: the first row of the colour table.
    public static let coloursInput = "colours"

    public static func usda() -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        let coordinate = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")],
                               ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let own = coordinate + "outy", time = b.number("ND_time_float", [])
        let pixel = b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(coordinate)outx", "float in2 = 0.5"]) + "out"
        let texture = b.add("ND_RealityKitTexture2D_color4", [("color4f", "out")],
                            ["float2 texcoord -> \(pixel)", "asset file -> \(materialPath).inputs:\(coloursInput)", "string u_wrap_mode = \"clamp_to_edge\"", "string v_wrap_mode = \"clamp_to_edge\"",
                             "string mip_filter = \"none\""]) + "out"
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")],
                            ["color3f color -> " + b.colour("ND_convert_color4_color3", ["color4f in -> \(texture)"]), "bool applyPostProcessToneMap = 1"]) + "out"

        func wave(_ speed: Float, _ start: Float) -> String { b.number("ND_sin_float", ["float in -> " + b.plus(b.times(time, speed), b.times(own, start))]) }
        // It swings from side to side and rolls with the swing; now and then it turns over.
        let swing = wave(1.7, 40), roll = b.plus(b.times(swing, 1.1), b.times(wave(0.6, 90), 2.4))
        let sine = b.number("ND_sin_float", ["float in -> \(roll)"]), cosine = b.number("ND_cos_float", ["float in -> \(roll)"])
        let out = b.parts(b.vector("ND_normal_vector3", ["string space = \"object\""])), reach = b.times(out.x, FallingLeaves.size)
        let east = b.plus(b.times(swing, 0.45), b.times(reach, b.plus(cosine, -1))), up = b.plus(b.times(reach, sine), b.times(wave(3.4, 80), 0.08))
        let south = b.times(wave(1.1, 60), 0.35)
        let offset = b.vector("ND_combine3_vector3", ["float in1 -> \(east)", "float in2 -> \(up)", "float in3 -> \(south)"])
        let vertex = b.add("ND_realitykit_geometrymodifier_2_0_vertexshader", [("token", "out")], ["float3 modelPositionOffset -> \(offset)"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Leaves"
            {
                asset inputs:\(coloursInput)
                token outputs:mtlx:surface.connect = <\(surface)>
                token outputs:realitykit:vertex.connect = <\(vertex)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
