"""Builds every model and texture of the Gearworks level.

    blender --background --python tools/blender/build_gearworks.py
    blender --background --python tools/blender/build_gearworks.py -- --no-bake
    blender --background --python tools/blender/build_gearworks.py -- --preview=C:/tmp/preview.png

Writes:
    cleanable/gearworks/<part>.obj + textures   the four parts the player cleans
    world/gearworks/room_<material>.obj         scenery (not cleanable)
    world/ladder/ladder_<material>.obj          the ladder
    tools/build/<part>_zone_full.png            zone maps before the reach pass
    tools/build/gearworks_layout.json           node positions for the Godot scene

Everything is modelled in Blender space (X right, Y away from the player,
Z up). The OBJ exporter turns that into Godot space: (x, z, -y).

After changing geometry, run the reach pass (tests/reach_tool.tscn) again:
it removes dirt from surfaces no player position can reach.
"""

import json
import math
import os
import sys

import bmesh
import bpy
import numpy as np
from mathutils import Matrix, Vector

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))
OUT_CLEAN = os.path.join(ROOT, "cleanable", "gearworks")
OUT_WORLD = os.path.join(ROOT, "world", "gearworks")
OUT_LADDER = os.path.join(ROOT, "world", "ladder")
OUT_BUILD = os.path.join(ROOT, "tools", "build")

ARGV = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
BAKE = "--no-bake" not in ARGV
PREVIEW = next((a.split("=", 1)[1] for a in ARGV if a.startswith("--preview=")), "")
BEVEL = "--no-bevel" not in ARGV

# -----------------------------------------------------------------------------
# Layout (Blender space, metres)
# -----------------------------------------------------------------------------

ROOM_X = 7.0      # half width
ROOM_Y = 5.0      # half depth
ROOM_Z = 7.0      # height

AXLE_Y = 1.5
AXLE_Z = 2.95
GEAR_X = -1.2
GEAR_WIDTH = 0.34
MODULE = 0.104
BIG_TEETH = 25
SMALL_TEETH = 10
CENTER_DISTANCE = (BIG_TEETH + SMALL_TEETH) * MODULE / 2.0 + 0.015
MESH_ANGLE = math.radians(225.0)   # direction big gear -> drive gear, in the YZ plane
DRIVE_Y = AXLE_Y + math.cos(MESH_ANGLE) * CENTER_DISTANCE
DRIVE_Z = AXLE_Z + math.sin(MESH_ANGLE) * CENTER_DISTANCE

STAND_X = -3.2
BOILER_X0, BOILER_X1 = 2.7, 4.7
BOILER_Y0, BOILER_Y1 = 0.6, 2.4
BOILER_TOP = 2.6
STACK_X = 3.7

# Zone colours: every channel 0, 0.5 or 1, as cleanable/zone_colors.txt asks.
# Sixteen, the most a cleanable supports (MAX_ZONES in cleanable_mesh.gd).
ZONE_COLORS = [
    (1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 0), (0, 1, 1), (1, 0, 1),
    (1, 0.5, 0), (0.5, 0, 1), (0, 1, 0.5), (1, 0, 0.5), (0.5, 1, 0), (0, 0.5, 1),
    (1, 1, 1), (1, 0.5, 1), (0.5, 1, 1), (1, 1, 0.5),
]

# Clean finish per look: colour, roughness, metallic.
TEAL = ((0.06, 0.225, 0.21), 0.48, 0.15)
TEAL_DARK = ((0.04, 0.15, 0.15), 0.5, 0.15)
STEEL = ((0.5, 0.51, 0.53), 0.34, 0.9)
IRON = ((0.11, 0.12, 0.13), 0.55, 0.6)
BRASS = ((0.62, 0.45, 0.16), 0.38, 0.9)

# Every zone is one "ding": a sound and a flash when it is finished. Zones are
# sized so a ding comes every 10 to 40 seconds of cleaning - small enough to
# keep them coming, big enough that each one is earned. See CLAUDE.md.
#
# The build functions tag faces with a coarse group (the numbers below); after
# the boolean union, refine_zones() cuts the mesh along the "cuts" planes and
# hands every face to its final zone with the part's classify function.


def _angle(c, y0, z0):
    """Angle of point c around an axle along X, in degrees: 0 = away from the
    player (+Y), 90 = up, 180 = toward the player, 270 = down."""
    return math.degrees(math.atan2(c.z - z0, c.y - y0)) % 360.0


def _axis_plane(y0, z0, degrees):
    """Plane containing the axle (along X through y0, z0) and the direction `degrees`."""
    a = math.radians(degrees)
    return (Vector((0.0, y0, z0)), Vector((0.0, -math.sin(a), math.cos(a))))


def _facing(n, c, center, names):
    """Zone by the side a face looks toward: names = (front -Y, back +Y, left -X, right +X).
    Faces looking up or down go by which side of `center` they sit on."""
    x, y = n.x, n.y
    if abs(n.z) > 0.7:
        x, y = c.x - center[0], c.y - center[1]
    if abs(x) > abs(y):
        return names[2] if x < 0 else names[3]
    return names[0] if y < 0 else names[1]


def classify_big_gear(group, c, n):
    a = _angle(c, AXLE_Y, AXLE_Z)
    if group == 0:  # teeth
        if 45 <= a < 135:
            return "Upper Teeth"
        if 135 <= a < 225:
            return "Front Teeth"
        if 225 <= a < 315:
            return "Lower Teeth"
        return "Back Teeth"
    if group == 1:  # rim
        return "Upper Rim" if a < 180 else "Lower Rim"
    if group == 2:  # spokes point at 0, 60, 120, ... degrees
        return "Spoke %d" % (int(((a + 30.0) % 360.0) // 60) + 1)
    if group == 3:
        return "Hub"
    if c.x < GEAR_X:
        return "Axle (Stand End)"
    return "Axle (Middle)" if c.x < 0.9 else "Axle (Boiler End)"


def classify_drive_gear(group, c, n):
    if group == 0:
        return "Upper Drive Teeth" if c.z > DRIVE_Z else "Lower Drive Teeth"
    if group == 1:
        return "Drive Hub (Stand Side)" if c.x < GEAR_X else "Drive Hub (Boiler Side)"
    return "Drive Shaft"


def classify_supports(group, c, n):
    if group == 1:
        return "Axle Bearing"
    if group == 3:
        return "Drive Bearing"
    if group == 0:
        if c.z < 0.19:
            return "Stand Base Plate"
        return _facing(n, c, (STAND_X, AXLE_Y), ("Stand Front", "Stand Back", "Stand Outer Side", "Stand Gear Side"))
    if c.z < 0.19:
        return "Pedestal Base Plate"
    return _facing(n, c, (-0.47, DRIVE_Y), ("Pedestal Front", "Pedestal Back", "Pedestal Sides", "Pedestal Sides"))


def classify_boiler(group, c, n):
    cx, cy = (BOILER_X0 + BOILER_X1) / 2, (BOILER_Y0 + BOILER_Y1) / 2
    if group == 0:
        return _facing(n, c, (cx, cy), ("Boiler Front", "Boiler Back", "Boiler Gear Side", "Boiler Far Side"))
    if group == 1:
        if abs(n.x) > 0.7:
            return "Dome Ends"
        return "Dome Front" if c.y < cy else "Dome Back"
    if group == 2:
        return "Fire Hatch"
    if group == 3:
        return "Smoke Stack"
    if (c.y - AXLE_Y) ** 2 + (c.z - AXLE_Z) ** 2 < 0.34 ** 2 and c.x < BOILER_X0 + 0.12:
        return "Axle Collar"
    if c.z < 0.16:
        return "Plinth"
    return "Lower Band" if c.z < 1.2 else "Upper Band"


PARTS = {
    "big_gear": {
        "label": "Big Gear",
        "zones": [("Upper Teeth", STEEL), ("Front Teeth", STEEL), ("Lower Teeth", STEEL), ("Back Teeth", STEEL),
                  ("Upper Rim", TEAL), ("Lower Rim", TEAL)]
                 + [("Spoke %d" % i, TEAL) for i in range(1, 7)]
                 + [("Hub", TEAL_DARK), ("Axle (Stand End)", STEEL), ("Axle (Middle)", STEEL), ("Axle (Boiler End)", STEEL)],
        "cuts": [_axis_plane(AXLE_Y, AXLE_Z, 45), _axis_plane(AXLE_Y, AXLE_Z, 135), _axis_plane(AXLE_Y, AXLE_Z, 0),
                 (Vector((0.9, 0, 0)), Vector((1, 0, 0)))],
        "classify": classify_big_gear,
        "origin": (GEAR_X, AXLE_Y, AXLE_Z),
        "size": 2048,
    },
    "drive_gear": {
        "label": "Drive Gear",
        "zones": [("Upper Drive Teeth", STEEL), ("Lower Drive Teeth", STEEL),
                  ("Drive Hub (Stand Side)", BRASS), ("Drive Hub (Boiler Side)", BRASS), ("Drive Shaft", STEEL)],
        "cuts": [_axis_plane(DRIVE_Y, DRIVE_Z, 0), (Vector((GEAR_X, 0, 0)), Vector((1, 0, 0)))],
        "classify": classify_drive_gear,
        "origin": (GEAR_X, DRIVE_Y, DRIVE_Z),
        "size": 1024,
    },
    "supports": {
        "label": "Supports",
        "zones": [("Stand Front", TEAL), ("Stand Back", TEAL), ("Stand Outer Side", TEAL), ("Stand Gear Side", TEAL),
                  ("Stand Base Plate", TEAL_DARK), ("Axle Bearing", IRON),
                  ("Pedestal Front", TEAL), ("Pedestal Back", TEAL), ("Pedestal Sides", TEAL),
                  ("Pedestal Base Plate", TEAL_DARK), ("Drive Bearing", IRON)],
        "cuts": [],
        "classify": classify_supports,
        "origin": (0.0, 0.0, 0.0),
        "size": 2048,
    },
    "boiler": {
        "label": "Boiler",
        "zones": [("Boiler Front", TEAL), ("Boiler Back", TEAL), ("Boiler Gear Side", TEAL), ("Boiler Far Side", TEAL),
                  ("Dome Front", TEAL_DARK), ("Dome Back", TEAL_DARK), ("Dome Ends", TEAL_DARK),
                  ("Fire Hatch", IRON), ("Smoke Stack", IRON),
                  ("Lower Band", BRASS), ("Upper Band", BRASS), ("Plinth", BRASS), ("Axle Collar", BRASS)],
        "cuts": [],
        "classify": classify_boiler,
        "origin": (0.0, 0.0, 0.0),
        "size": 2048,
    },
}

# -----------------------------------------------------------------------------
# Scene + mesh helpers
# -----------------------------------------------------------------------------

bpy.ops.wm.read_factory_settings(use_empty=True)
SCENE = bpy.context.scene
ZONE_MATS = []
for i in range(len(ZONE_COLORS)):
    m = bpy.data.materials.new("zone_%d" % i)
    m.diffuse_color = (*ZONE_COLORS[i], 1.0)
    ZONE_MATS.append(m)


def log(*args):
    print("[gearworks]", *args)
    sys.stdout.flush()


def _finish(name, bm, zone=0):
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    for m in ZONE_MATS:
        me.materials.append(m)
    for p in me.polygons:
        p.material_index = zone
    ob = bpy.data.objects.new(name, me)
    SCENE.collection.objects.link(ob)
    return ob


def box(center, size, zone=0, rot=None):
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1.0)
    m = Matrix.Translation(Vector(center))
    if rot is not None:
        m = m @ rot.to_4x4()
    m = m @ Matrix.Diagonal((size[0], size[1], size[2], 1.0))
    bmesh.ops.transform(bm, matrix=m, verts=bm.verts)
    return _finish("box", bm, zone)


def hexa(bottom, top, zone=0):
    """Solid between two quads (4 points each, same winding)."""
    bm = bmesh.new()
    b = [bm.verts.new(p) for p in bottom]
    t = [bm.verts.new(p) for p in top]
    bm.faces.new(b)
    bm.faces.new(t)
    for i in range(4):
        j = (i + 1) % 4
        bm.faces.new((b[i], b[j], t[j], t[i]))
    return _finish("hexa", bm, zone)


def frustum(base_center, base_size, top_size, height, zone=0, top_shift=(0.0, 0.0)):
    cx, cy, cz = base_center
    bx, by = base_size[0] / 2, base_size[1] / 2
    tx, ty = top_size[0] / 2, top_size[1] / 2
    sx, sy = top_shift
    bottom = [(cx - bx, cy - by, cz), (cx + bx, cy - by, cz), (cx + bx, cy + by, cz), (cx - bx, cy + by, cz)]
    top = [(cx + sx - tx, cy + sy - ty, cz + height), (cx + sx + tx, cy + sy - ty, cz + height),
           (cx + sx + tx, cy + sy + ty, cz + height), (cx + sx - tx, cy + sy + ty, cz + height)]
    return hexa(bottom, top, zone)


def cyl(p0, p1, r0, zone=0, seg=32, r1=None):
    p0, p1 = Vector(p0), Vector(p1)
    d = p1 - p0
    bm = bmesh.new()
    bmesh.ops.create_cone(bm, cap_ends=True, cap_tris=False, segments=seg,
                          radius1=r0, radius2=r0 if r1 is None else r1, depth=d.length)
    rot = Vector((0, 0, 1)).rotation_difference(d.normalized()).to_matrix().to_4x4()
    bmesh.ops.transform(bm, matrix=Matrix.Translation((p0 + p1) / 2) @ rot, verts=bm.verts)
    return _finish("cyl", bm, zone)


def sphere(center, radius, zone=0, seg=16):
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=seg, v_segments=seg // 2, radius=radius)
    bmesh.ops.transform(bm, matrix=Matrix.Translation(Vector(center)), verts=bm.verts)
    return _finish("sphere", bm, zone)


def beam(p0, p1, sx, sy, zone=0, up=(0, 0, 1)):
    """Box of cross-section sx * sy running from p0 to p1."""
    p0, p1 = Vector(p0), Vector(p1)
    d = p1 - p0
    z = d.normalized()
    ref = Vector(up)
    if abs(z.dot(ref)) > 0.99:
        ref = Vector((1, 0, 0))
    x = ref.cross(z).normalized()
    y = z.cross(x)
    rot = Matrix((x, y, z)).transposed()
    return box((p0 + p1) / 2, (sx, sy, d.length), zone, rot)


def prism(profile, axis, a0, a1, zone=0):
    """Extrudes a 2D polygon. axis 'X': points are (y, z); axis 'Y': (x, z)."""
    bm = bmesh.new()

    def place(p, a):
        return (a, p[0], p[1]) if axis == "X" else (p[0], a, p[1])

    lo = [bm.verts.new(place(p, a0)) for p in profile]
    hi = [bm.verts.new(place(p, a1)) for p in profile]
    bm.faces.new(lo)
    bm.faces.new(hi)
    n = len(profile)
    for i in range(n):
        j = (i + 1) % n
        bm.faces.new((lo[i], lo[j], hi[j], hi[i]))
    return _finish("prism", bm, zone)


def gear_ring(center, teeth, module, width, r_inner, phase, zone_teeth, zone_rim):
    """Toothed ring around the X axis. `phase` is the angle of tooth 0 (YZ plane)."""
    cx, cy, cz = center
    rp = teeth * module / 2.0
    ra = rp + module
    rf = rp - 1.2 * module
    pitch = math.tau / teeth
    a_root = 0.27 * pitch
    a_tip = 0.15 * pitch

    bm = bmesh.new()

    def v(x, r, ang):
        return bm.verts.new((cx + x, cy + r * math.cos(ang), cz + r * math.sin(ang)))

    rings = {}
    for side, x in (("lo", -width / 2), ("hi", width / 2)):
        root, inner, tips = [], [], []
        for k in range(teeth):
            th = phase + k * pitch
            for ang in (th - a_root, th + a_root, th + pitch / 2):
                root.append(v(x, rf, ang))
                inner.append(v(x, r_inner, ang))
            tips.append((v(x, ra, th - a_tip), v(x, ra, th + a_tip)))
        rings[side] = (root, inner, tips)

    n = teeth * 3
    teeth_faces, rim_faces = [], []
    for side in ("lo", "hi"):
        root, inner, tips = rings[side]
        for k in range(teeth):
            teeth_faces.append(bm.faces.new((root[k * 3], tips[k][0], tips[k][1], root[k * 3 + 1])))
        for i in range(n):
            j = (i + 1) % n
            rim_faces.append(bm.faces.new((root[i], root[j], inner[j], inner[i])))
    lo, hi = rings["lo"], rings["hi"]
    for k in range(teeth):
        a, b = k * 3, k * 3 + 1
        teeth_faces.append(bm.faces.new((lo[0][a], lo[2][k][0], hi[2][k][0], hi[0][a])))        # flank
        teeth_faces.append(bm.faces.new((lo[2][k][0], lo[2][k][1], hi[2][k][1], hi[2][k][0])))  # tip
        teeth_faces.append(bm.faces.new((lo[2][k][1], lo[0][b], hi[0][b], hi[2][k][1])))        # flank
        for i in (k * 3 + 1, k * 3 + 2):                                                        # root land
            j = (i + 1) % n
            teeth_faces.append(bm.faces.new((lo[0][i], lo[0][j], hi[0][j], hi[0][i])))
    for i in range(n):
        j = (i + 1) % n
        rim_faces.append(bm.faces.new((lo[1][i], lo[1][j], hi[1][j], hi[1][i])))

    for f in teeth_faces:
        f.material_index = zone_teeth
    for f in rim_faces:
        f.material_index = zone_rim
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    me = bpy.data.meshes.new("gear")
    bm.to_mesh(me)
    bm.free()
    for m in ZONE_MATS:
        me.materials.append(m)
    ob = bpy.data.objects.new("gear", me)
    SCENE.collection.objects.link(ob)
    return ob


def rot_x(ob, center, angle):
    """Rotates an object's mesh around the X axis through `center`."""
    c = Vector(center)
    ob.data.transform(Matrix.Translation(c) @ Matrix.Rotation(angle, 4, "X") @ Matrix.Translation(-c))
    return ob


def join(name, objs):
    bm = bmesh.new()
    for ob in objs:
        bm.from_mesh(ob.data)
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    for m in ZONE_MATS:
        me.materials.append(m)
    for ob in objs:
        old = ob.data
        bpy.data.objects.remove(ob)
        bpy.data.meshes.remove(old)
    out = bpy.data.objects.new(name, me)
    SCENE.collection.objects.link(out)
    return out


def union(name, base, tools):
    """Boolean union, so no surface is left hidden inside another solid."""
    for tool in tools:
        mod = base.modifiers.new("union", "BOOLEAN")
        mod.operation = "UNION"
        mod.solver = "EXACT"
        mod.object = tool
        if hasattr(mod, "material_mode"):
            mod.material_mode = "INDEX"
    dg = bpy.context.evaluated_depsgraph_get()
    me = bpy.data.meshes.new_from_object(base.evaluated_get(dg))
    me.name = name
    for ob in [base] + list(tools):
        old = ob.data
        bpy.data.objects.remove(ob)
        bpy.data.meshes.remove(old)
    out = bpy.data.objects.new(name, me)
    SCENE.collection.objects.link(out)
    return out


def refine_zones(ob, part):
    """Cuts the mesh along the part's planes, then moves every face from its
    coarse group to its final zone (see PARTS)."""
    me = ob.data
    bm = bmesh.new()
    bm.from_mesh(me)
    for co, no in part["cuts"]:
        geom = bm.verts[:] + bm.edges[:] + bm.faces[:]
        bmesh.ops.bisect_plane(bm, geom=geom, dist=0.00002, plane_co=co, plane_no=no)
    names = [z[0] for z in part["zones"]]
    for f in bm.faces:
        f.material_index = names.index(part["classify"](f.material_index, f.calc_center_median(), f.normal))
    bm.to_mesh(me)
    bm.free()
    return ob


def zone_areas(ob, part):
    areas = [0.0] * len(part["zones"])
    for p in ob.data.polygons:
        areas[p.material_index] += p.area
    return ", ".join("%s %.2f" % (z[0], a) for z, a in zip(part["zones"], areas))


def finalize(ob, bevel=0.007, drop_floor=True):
    """Chamfer, triangulate, shade. Returns the object."""
    me = ob.data
    bm = bmesh.new()
    bm.from_mesh(me)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=0.0002)
    if drop_floor:
        doomed = [f for f in bm.faces if f.normal.z < -0.95 and f.calc_center_median().z < 0.002]
        if doomed:
            bmesh.ops.delete(bm, geom=doomed, context="FACES")
    bm.to_mesh(me)
    bm.free()

    if BEVEL and bevel > 0.0:
        mod = ob.modifiers.new("bevel", "BEVEL")
        mod.width = bevel
        mod.segments = 1
        mod.limit_method = "ANGLE"
        mod.angle_limit = math.radians(40)
        mod.harden_normals = False
        dg = bpy.context.evaluated_depsgraph_get()
        new_me = bpy.data.meshes.new_from_object(ob.evaluated_get(dg))
        ob.modifiers.clear()
        ob.data = new_me
        bpy.data.meshes.remove(me)
        me = new_me

    bm = bmesh.new()
    bm.from_mesh(me)
    bmesh.ops.triangulate(bm, faces=bm.faces)
    bmesh.ops.dissolve_degenerate(bm, edges=bm.edges, dist=0.00005)
    for f in bm.faces:
        f.smooth = True
    for e in bm.edges:
        e.smooth = len(e.link_faces) == 2 and e.calc_face_angle(0.0) < math.radians(32)
    bm.to_mesh(me)
    bm.free()
    return ob


def split_hollow_regions(ob, min_size=0.6, max_fill=0.45, sectors=8):
    """Cuts flat ring-shaped regions (frames, annuli) into sectors.

    Unwrapped whole, a ring claims its entire bounding square of texture space
    and wastes the hole in the middle. Cut into sectors it packs as strips.
    The cut only un-welds vertices; nothing changes on screen.
    """
    me = ob.data
    bm = bmesh.new()
    bm.from_mesh(me)
    bm.faces.ensure_lookup_table()
    visited = set()
    cuts = set()
    for seed in bm.faces:
        if seed.index in visited:
            continue
        n = seed.normal.copy()
        region = [seed]
        visited.add(seed.index)
        stack = [seed]
        while stack:
            cur = stack.pop()
            for e in cur.edges:
                for g in e.link_faces:
                    if g.index not in visited and g.normal.dot(n) > 0.9995:
                        visited.add(g.index)
                        region.append(g)
                        stack.append(g)
        if len(region) < 8:
            continue
        if abs(n.z) > 0.9:
            u = Vector((1, 0, 0))
        elif abs(n.x) > 0.9:
            u = Vector((0, 1, 0))
        else:
            u = Vector((1, 0, 0))
        u = (u - n * u.dot(n)).normalized()
        v = n.cross(u)
        us = [vert.co.dot(u) for g in region for vert in g.verts]
        vs = [vert.co.dot(v) for g in region for vert in g.verts]
        su, sv = max(us) - min(us), max(vs) - min(vs)
        if max(su, sv) < min_size or min(su, sv) < 1e-4:
            continue
        if sum(g.calc_area() for g in region) / (su * sv) > max_fill:
            continue
        cu, cv = (max(us) + min(us)) / 2, (max(vs) + min(vs)) / 2
        sector = {}
        for g in region:
            c = g.calc_center_median()
            ang = math.atan2((c.dot(v) - cv) / sv, (c.dot(u) - cu) / su) % math.tau
            sector[g.index] = int(ang / (math.tau / sectors))
        for g in region:
            for e in g.edges:
                linked = [h for h in e.link_faces if h.index in sector]
                if len(linked) == 2 and sector[linked[0].index] != sector[linked[1].index]:
                    cuts.add(e)
    if cuts:
        bmesh.ops.split_edges(bm, edges=list(cuts))
    bm.to_mesh(me)
    bm.free()
    return len(cuts)


def select_only(ob):
    for o in SCENE.objects:
        o.select_set(False)
    ob.select_set(True)
    bpy.context.view_layer.objects.active = ob


def unwrap(ob, margin):
    select_only(ob)
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(66), island_margin=margin, area_weight=0.0, correct_aspect=True)
    bpy.ops.object.mode_set(mode="OBJECT")


def surface_area(ob):
    return sum(p.area for p in ob.data.polygons)

# -----------------------------------------------------------------------------
# Cleanable parts
# -----------------------------------------------------------------------------

def bolt_ring(center, radius, count, x0, x1, bolt_r, zone, phase=0.0):
    """Hex bolts on a circle around the X axis, spanning x0..x1."""
    parts = []
    for i in range(count):
        a = phase + math.tau * i / count
        y = center[1] + radius * math.cos(a)
        z = center[2] + radius * math.sin(a)
        parts.append(cyl((x0, y, z), (x1, y, z), bolt_r, zone, seg=6))
    return join("bolts", parts)


def build_big_gear():
    c = (GEAR_X, AXLE_Y, AXLE_Z)
    # A tooth points straight at the drive gear.
    ring = gear_ring(c, BIG_TEETH, MODULE, GEAR_WIDTH, 0.98, MESH_ANGLE, 0, 1)

    spokes = []
    for i in range(6):
        a = math.radians(30) + math.tau * i / 6
        bottom = [(GEAR_X - 0.08, AXLE_Y - 0.13, AXLE_Z + 0.30), (GEAR_X + 0.08, AXLE_Y - 0.13, AXLE_Z + 0.30),
                  (GEAR_X + 0.08, AXLE_Y + 0.13, AXLE_Z + 0.30), (GEAR_X - 0.08, AXLE_Y + 0.13, AXLE_Z + 0.30)]
        top = [(GEAR_X - 0.065, AXLE_Y - 0.09, AXLE_Z + 1.01), (GEAR_X + 0.065, AXLE_Y - 0.09, AXLE_Z + 1.01),
               (GEAR_X + 0.065, AXLE_Y + 0.09, AXLE_Z + 1.01), (GEAR_X - 0.065, AXLE_Y + 0.09, AXLE_Z + 1.01)]
        spokes.append(rot_x(hexa(bottom, top, 2), c, a))
    spokes = join("spokes", spokes)

    hub = cyl((GEAR_X - 0.27, AXLE_Y, AXLE_Z), (GEAR_X + 0.27, AXLE_Y, AXLE_Z), 0.37, 3, seg=40)
    flange = cyl((GEAR_X - 0.20, AXLE_Y, AXLE_Z), (GEAR_X + 0.20, AXLE_Y, AXLE_Z), 0.47, 3, seg=40)
    bolts = bolt_ring(c, 0.42, 8, GEAR_X - 0.235, GEAR_X + 0.235, 0.032, 3, math.radians(22.5))

    axle = cyl((-3.62, AXLE_Y, AXLE_Z), (2.95, AXLE_Y, AXLE_Z), 0.14, 4, seg=32)
    collars = join("collars", [
        cyl((-2.78, AXLE_Y, AXLE_Z), (-2.66, AXLE_Y, AXLE_Z), 0.2, 4, seg=32),
        cyl((2.2, AXLE_Y, AXLE_Z), (2.32, AXLE_Y, AXLE_Z), 0.2, 4, seg=32),
        cyl((0.55, AXLE_Y, AXLE_Z), (0.75, AXLE_Y, AXLE_Z), 0.22, 4, seg=32),
    ])
    ob = union("big_gear", ring, [spokes, hub, flange, bolts, axle, collars])
    return finalize(refine_zones(ob, PARTS["big_gear"]))


def build_drive_gear():
    c = (GEAR_X, DRIVE_Y, DRIVE_Z)
    pitch = math.tau / SMALL_TEETH
    # A gap faces the big gear's tooth.
    ring = gear_ring(c, SMALL_TEETH, MODULE, GEAR_WIDTH, 0.23, MESH_ANGLE + math.pi + pitch / 2, 0, 1)
    hub = cyl((GEAR_X - 0.23, DRIVE_Y, DRIVE_Z), (GEAR_X + 0.23, DRIVE_Y, DRIVE_Z), 0.27, 1, seg=32)
    bolts = bolt_ring(c, 0.19, 6, GEAR_X - 0.26, GEAR_X + 0.26, 0.03, 1)
    shaft = cyl((GEAR_X - 0.36, DRIVE_Y, DRIVE_Z), (0.12, DRIVE_Y, DRIVE_Z), 0.09, 2, seg=24)
    caps = join("caps", [
        cyl((GEAR_X - 0.42, DRIVE_Y, DRIVE_Z), (GEAR_X - 0.33, DRIVE_Y, DRIVE_Z), 0.14, 2, seg=24),
        cyl((0.06, DRIVE_Y, DRIVE_Z), (0.18, DRIVE_Y, DRIVE_Z), 0.15, 2, seg=24),
    ])
    ob = union("drive_gear", ring, [hub, bolts, shaft, caps])
    return finalize(refine_zones(ob, PARTS["drive_gear"]))


def build_supports():
    # Axle stand: tall tapered tower with the main bearing on top.
    tower = frustum((STAND_X, AXLE_Y, 0.1), (0.9, 1.3), (0.46, 0.62), 2.62, 0)
    plate = box((STAND_X, AXLE_Y, 0.06), (1.15, 1.55, 0.12), 0)
    rib_a = box((STAND_X, AXLE_Y, 1.0), (0.98, 0.1, 0.1), 0)
    rib_b = box((STAND_X, AXLE_Y, 1.9), (0.74, 0.1, 0.1), 0)
    bearing = cyl((STAND_X - 0.27, AXLE_Y, AXLE_Z), (STAND_X + 0.27, AXLE_Y, AXLE_Z), 0.34, 1, seg=32)
    cap = box((STAND_X, AXLE_Y, AXLE_Z + 0.33), (0.4, 0.5, 0.1), 1)
    anchors = join("anchors", [cyl((STAND_X + sx * 0.47, AXLE_Y + sy * 0.66, 0.1), (STAND_X + sx * 0.47, AXLE_Y + sy * 0.66, 0.18), 0.045, 0, seg=6)
                               for sx in (-1, 1) for sy in (-1, 1)])
    stand = union("stand", tower, [plate, rib_a, rib_b, bearing, cap, anchors])

    # Drive pedestal: short block that carries the drive shaft.
    px = -0.47
    ped = frustum((px, DRIVE_Y, 0.1), (0.84, 0.92), (0.52, 0.5), DRIVE_Z - 0.28, 2)
    pplate = box((px, DRIVE_Y, 0.06), (1.05, 1.12, 0.12), 2)
    pbearing = cyl((px - 0.3, DRIVE_Y, DRIVE_Z), (px + 0.3, DRIVE_Y, DRIVE_Z), 0.25, 3, seg=32)
    pcap = box((px, DRIVE_Y, DRIVE_Z + 0.24), (0.36, 0.36, 0.08), 3)
    panchors = join("panchors", [cyl((px + sx * 0.43, DRIVE_Y + sy * 0.46, 0.1), (px + sx * 0.43, DRIVE_Y + sy * 0.46, 0.18), 0.04, 2, seg=6)
                                 for sx in (-1, 1) for sy in (-1, 1)])
    pedestal = union("pedestal", ped, [pplate, pbearing, pcap, panchors])

    return finalize(refine_zones(join("supports", [stand, pedestal]), PARTS["supports"]))


def build_boiler():
    cx = (BOILER_X0 + BOILER_X1) / 2
    cy = (BOILER_Y0 + BOILER_Y1) / 2
    sx = BOILER_X1 - BOILER_X0
    sy = BOILER_Y1 - BOILER_Y0
    body = box((cx, cy, (0.15 + BOILER_TOP) / 2), (sx, sy, BOILER_TOP - 0.15), 0)
    plinth = box((cx, cy, 0.075), (sx + 0.24, sy + 0.24, 0.15), 4)

    # Barrel-vault dome: half ellipse seen from the gear side.
    ry, rz = sy / 2 + 0.04, 0.9
    profile = [(cy - ry, BOILER_TOP - 0.1)]
    for i in range(25):
        a = math.pi * i / 24
        profile.append((cy - ry * math.cos(a), BOILER_TOP + rz * math.sin(a)))
    profile.append((cy + ry, BOILER_TOP - 0.1))
    dome = prism(profile, "X", BOILER_X0 - 0.04, BOILER_X1 + 0.04, 1)

    bands = [box((cx, cy, z), (sx + 0.08, sy + 0.08, 0.11), 4) for z in (0.72, 1.72)]

    # Fire hatch on the side facing the player.
    hx, hw = STACK_X, 0.4
    hatch_profile = [(hx - hw, 0.5), (hx + hw, 0.5), (hx + hw, 1.3)]
    for i in range(1, 16):
        a = math.pi * i / 16
        hatch_profile.append((hx + hw * math.cos(a), 1.3 + hw * math.sin(a)))
    hatch_profile.append((hx - hw, 1.3))
    hatch = prism(hatch_profile, "Y", BOILER_Y0 - 0.07, BOILER_Y0 + 0.03, 2)
    hinges = join("hinges", [box((hx - hw - 0.05, BOILER_Y0 - 0.05, z), (0.16, 0.1, 0.1), 2) for z in (0.75, 1.3)])
    handle = box((hx + hw - 0.1, BOILER_Y0 - 0.1, 1.05), (0.07, 0.1, 0.26), 2)
    hatch_bolts = join("hatch_bolts", [cyl((hx + bx, BOILER_Y0 - 0.1, bz), (hx + bx, BOILER_Y0 - 0.05, bz), 0.03, 2, seg=6)
                                       for bx, bz in ((-0.3, 0.6), (0.0, 0.6), (0.3, 0.6), (-0.3, 1.25), (0.0, 1.55))])

    collar = cyl((BOILER_X0 - 0.16, AXLE_Y, AXLE_Z), (BOILER_X0 + 0.1, AXLE_Y, AXLE_Z), 0.3, 4, seg=32)
    stack = cyl((STACK_X, cy, 3.3), (STACK_X, cy, 4.3), 0.24, 3, seg=32)
    stack_flange = join("flanges", [
        cyl((STACK_X, cy, 4.2), (STACK_X, cy, 4.3), 0.34, 3, seg=32),
        cyl((STACK_X, cy, 3.4), (STACK_X, cy, 3.56), 0.32, 3, seg=32),
    ])
    ob = union("boiler", body, [plinth, dome] + bands + [hatch, hinges, handle, hatch_bolts, collar, stack, stack_flange])
    return finalize(refine_zones(ob, PARTS["boiler"]))

# -----------------------------------------------------------------------------
# Scenery
# -----------------------------------------------------------------------------

def quad(points):
    bm = bmesh.new()
    bm.faces.new([bm.verts.new(p) for p in points])
    me = bpy.data.meshes.new("quad")
    bm.to_mesh(me)
    bm.free()
    ob = bpy.data.objects.new("quad", me)
    SCENE.collection.objects.link(ob)
    return ob


def plain(ob):
    """Scenery pieces carry no zone materials."""
    ob.data.materials.clear()
    return ob


LAMPS = []          # bulb positions (Blender space)
STATUS_LAMPS = []   # one per cleanable part, on the status board


def build_room():
    X, Y, Z = ROOM_X, ROOM_Y, ROOM_Z
    groups = {"floor": [], "brick": [], "ceiling": [], "steel": [], "glass": [], "door": []}

    groups["floor"].append(quad([(-X, -Y, 0), (X, -Y, 0), (X, Y, 0), (-X, Y, 0)]))
    groups["ceiling"].append(quad([(-X, Y, Z), (X, Y, Z), (X, -Y, Z), (-X, -Y, Z)]))
    groups["brick"] += [
        quad([(-X, Y, 0), (X, Y, 0), (X, Y, Z), (-X, Y, Z)]),        # back
        quad([(X, -Y, 0), (-X, -Y, 0), (-X, -Y, Z), (X, -Y, Z)]),    # front
        quad([(-X, -Y, 0), (-X, Y, 0), (-X, Y, Z), (-X, -Y, Z)]),    # left
        quad([(X, Y, 0), (X, -Y, 0), (X, -Y, Z), (X, Y, Z)]),        # right
    ]

    s = groups["steel"]
    col = 0.28
    for x in (-X + col / 2, -3.5, 0.0, 3.5, X - col / 2):
        for y in (-Y + col / 2, Y - col / 2):
            s.append(box((x, y, Z / 2), (col, col, Z)))
    for x in (-X + col / 2, X - col / 2):
        s.append(box((x, 0.0, Z / 2), (col, col, Z)))
    # Girts and cross braces on the back and front walls
    for y in (Y - 0.08, -Y + 0.08):
        s.append(box((0, y, 3.5), (2 * X, 0.12, 0.2)))
        for x0, x1 in ((-X + col, -3.5), (-3.5, 0.0), (0.0, 3.5), (3.5, X - col)):
            s.append(beam((x0, y, 3.7), (x1, y, 6.3), 0.09, 0.09))
            s.append(beam((x1, y, 3.7), (x0, y, 6.3), 0.09, 0.09))
    for x in (-X + 0.08, X - 0.08):
        s.append(box((x, 0, 3.5), (0.12, 2 * Y, 0.2)))
    # Roof beams
    for y in (-3.3, 0.0, 3.3):
        s.append(box((0, y, Z - 0.4), (2 * X, 0.24, 0.44)))
    for x in (-5.25, -1.75, 1.75, 5.25):
        s.append(box((x, 0, Z - 0.13), (0.18, 2 * Y, 0.26)))
    # Flue from the boiler stack to the right wall
    cy = (BOILER_Y0 + BOILER_Y1) / 2
    s.append(cyl((STACK_X, cy, 4.3), (STACK_X, cy, 5.6), 0.21, seg=24))
    s.append(sphere((STACK_X, cy, 5.6), 0.27))
    s.append(cyl((STACK_X, cy, 5.6), (X, cy, 5.6), 0.21, seg=24))
    s.append(cyl((X - 0.12, cy, 5.6), (X, cy, 5.6), 0.32, seg=24))
    # Service pipes along the back wall
    s.append(cyl((-X, Y - 0.14, 0.85), (X, Y - 0.14, 0.85), 0.07, seg=12))
    s.append(cyl((-X, Y - 0.14, 1.1), (X, Y - 0.14, 1.1), 0.05, seg=12))
    for x in (-5.5, -2.0, 1.5, 5.0):
        s.append(box((x, Y - 0.07, 0.97), (0.08, 0.14, 0.42)))

    # Window high on the left wall (the light shaft comes through it)
    wy0, wy1, wz0, wz1 = -0.4, 2.4, 4.0, 6.2
    wx = -X + 0.04
    groups["glass"].append(quad([(wx, wy0, wz0), (wx, wy1, wz0), (wx, wy1, wz1), (wx, wy0, wz1)]))
    fr = 0.12
    s.append(box((-X + 0.07, (wy0 + wy1) / 2, wz0 - fr / 2), (0.14, wy1 - wy0 + 2 * fr, fr)))
    s.append(box((-X + 0.07, (wy0 + wy1) / 2, wz1 + fr / 2), (0.14, wy1 - wy0 + 2 * fr, fr)))
    s.append(box((-X + 0.07, wy0 - fr / 2, (wz0 + wz1) / 2), (0.14, fr, wz1 - wz0)))
    s.append(box((-X + 0.07, wy1 + fr / 2, (wz0 + wz1) / 2), (0.14, fr, wz1 - wz0)))
    for i in (1, 2, 3):
        y = wy0 + (wy1 - wy0) * i / 4
        s.append(box((-X + 0.07, y, (wz0 + wz1) / 2), (0.08, 0.05, wz1 - wz0)))
    for i in (1, 2):
        z = wz0 + (wz1 - wz0) * i / 3
        s.append(box((-X + 0.07, (wy0 + wy1) / 2, z), (0.08, wy1 - wy0, 0.05)))

    # Arched door on the back wall (decoration)
    dx, dw = -5.0, 0.62
    door_profile = [(dx - dw, 0.0), (dx + dw, 0.0), (dx + dw, 1.7)]
    for i in range(1, 12):
        a = math.pi * i / 12
        door_profile.append((dx + dw * math.cos(a), 1.7 + dw * math.sin(a)))
    door_profile.append((dx - dw, 1.7))
    groups["door"].append(prism(door_profile, "Y", Y - 0.07, Y - 0.01))
    frame_profile_outer = [(dx - dw - 0.14, 0.0), (dx + dw + 0.14, 0.0), (dx + dw + 0.14, 1.7)]
    for i in range(1, 12):
        a = math.pi * i / 12
        frame_profile_outer.append((dx + (dw + 0.14) * math.cos(a), 1.7 + (dw + 0.14) * math.sin(a)))
    frame_profile_outer.append((dx - dw - 0.14, 1.7))
    s.append(prism(frame_profile_outer, "Y", Y - 0.05, Y - 0.005))
    s.append(box((dx + dw - 0.14, Y - 0.1, 1.05), (0.05, 0.08, 0.2)))
    for z in (0.45, 1.35):
        s.append(box((dx, Y - 0.085, z), (2 * dw, 0.03, 0.09)))

    # Wall lamps: bracket, arm and shade. The bulbs are added in Godot.
    def lamp(pos, out):
        px, py, pz = pos
        ox, oy = out
        s.append(box((px, py, pz), (0.14 + abs(oy) * 0.0, 0.14, 0.2)))
        tip = (px + ox * 0.45, py + oy * 0.45, pz + 0.12)
        s.append(beam((px, py, pz + 0.05), tip, 0.04, 0.04))
        shade = cyl((tip[0], tip[1], tip[2] - 0.2), (tip[0], tip[1], tip[2]), 0.24, seg=20, r1=0.05)
        s.append(shade)
        LAMPS.append((tip[0], tip[1], tip[2] - 0.17))

    lamp((-2.0, Y - 0.07, 4.5), (0, -1))
    lamp((2.2, Y - 0.07, 4.5), (0, -1))
    lamp((X - 0.07, -1.8, 4.5), (-1, 0))
    lamp((-X + 0.07, -2.4, 4.5), (1, 0))
    lamp((0.0, -Y + 0.07, 4.5), (0, 1))

    # Status board: one lamp per machine part. Faces -X, toward the entrance.
    bx, by = -2.0, -2.45
    s.append(box((bx, by - 0.5, 0.6), (0.08, 0.08, 1.2)))
    s.append(box((bx, by + 0.5, 0.6), (0.08, 0.08, 1.2)))
    s.append(box((bx, by, 1.42), (0.07, 1.5, 0.62)))
    for i in range(4):
        ly = by + 0.54 - i * 0.36
        s.append(cyl((bx - 0.035, ly, 1.5), (bx - 0.06, ly, 1.5), 0.075, seg=16))
        STATUS_LAMPS.append((bx - 0.075, ly, 1.5))

    out = {}
    for name, objs in groups.items():
        ob = join("room_" + name, [plain(o) for o in objs])
        ob.data.materials.clear()
        if name in ("steel", "door"):
            finalize(ob, bevel=0.0, drop_floor=False)
        out[name] = ob
    return out


LADDER_HEIGHT = 3.9
LADDER_BASE = 0.72     # how far the feet stand from the centre line
LADDER_TOP = 0.05


def build_ladder():
    """Two-sided A-frame step ladder. Origin on the floor under the top cap;
    the sides face Blender -Y / +Y, which is Godot +Z / -Z."""
    H = LADDER_HEIGHT
    frame, steps = [], []

    def rail_point(side, front, t):
        half_w = 0.36 + (0.24 - 0.36) * t
        y = (LADDER_BASE + (LADDER_TOP - LADDER_BASE) * t) * (-1 if front else 1)
        return Vector((side * half_w, y, H * t))

    for side in (-1, 1):
        for front in (True, False):
            frame.append(beam(rail_point(side, front, 0.0), rail_point(side, front, 1.0), 0.075, 0.035, up=(1, 0, 0)))
    # Top cap the player can stand on (ladder.gd: cap_size, cap_thickness)
    frame.append(box((0, 0, H + 0.03), (0.62, 0.30, 0.06)))

    # Steps on both sides: either one can be climbed
    for front in (True, False):
        z = 0.3
        while z < H - 0.25:
            t = z / H
            a, b = rail_point(-1, front, t), rail_point(1, front, t)
            steps.append(beam(a, b, 0.03, 0.09, up=(0, 0, 1)))
            z += 0.3
    # Spreader bars
    for side in (-1, 1):
        t = 1.45 / H
        steps.append(beam(rail_point(side, True, t), rail_point(side, False, t), 0.022, 0.03, up=(1, 0, 0)))
    # Rubber feet
    for side in (-1, 1):
        for front in (True, False):
            p = rail_point(side, front, 0.0)
            steps.append(box((p.x, p.y, 0.025), (0.11, 0.09, 0.05)))

    frame = finalize(plain(join("ladder_frame", [plain(o) for o in frame])), bevel=0.0, drop_floor=False)
    steps = finalize(plain(join("ladder_steps", [plain(o) for o in steps])), bevel=0.0, drop_floor=False)
    return {"frame": frame, "steps": steps}

# -----------------------------------------------------------------------------
# Materials for baking
# -----------------------------------------------------------------------------

def _noise(nt, coords, scale, detail=6.0, roughness=0.6, distortion=0.0):
    n = nt.nodes.new("ShaderNodeTexNoise")
    n.inputs["Scale"].default_value = scale
    n.inputs["Detail"].default_value = detail
    n.inputs["Roughness"].default_value = roughness
    n.inputs["Distortion"].default_value = distortion
    nt.links.new(coords, n.inputs["Vector"])
    return n.outputs[0]


def _ramp(nt, value, stops):
    r = nt.nodes.new("ShaderNodeValToRGB")
    elements = r.color_ramp.elements
    while len(elements) < len(stops):
        elements.new(0.5)
    for el, (pos, color) in zip(elements, stops):
        el.position = pos
        el.color = (*color, 1.0) if len(color) == 3 else color
    nt.links.new(value, r.inputs[0])
    return r.outputs[0]


def _mix(nt, factor, a, b):
    m = nt.nodes.new("ShaderNodeMix")
    m.data_type = "RGBA"
    for socket, value in ((m.inputs[0], factor), (m.inputs[6], a), (m.inputs[7], b)):
        if isinstance(value, (int, float)):
            socket.default_value = value
        elif isinstance(value, tuple):
            socket.default_value = (*value, 1.0)
        else:
            nt.links.new(value, socket)
    return m.outputs[2]


def _math(nt, op, a, b=None):
    m = nt.nodes.new("ShaderNodeMath")
    m.operation = op
    for socket, value in ((m.inputs[0], a), (m.inputs[1], b)):
        if value is None:
            continue
        if isinstance(value, (int, float)):
            socket.default_value = value
        else:
            nt.links.new(value, socket)
    return m.outputs[0]


def _new_material(name):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    nt = mat.node_tree
    bsdf = next(n for n in nt.nodes if n.bl_idname == "ShaderNodeBsdfPrincipled")
    coords = nt.nodes.new("ShaderNodeTexCoord").outputs["Object"]
    target = nt.nodes.new("ShaderNodeTexImage")
    target.name = "BakeTarget"
    return mat, nt, bsdf, coords


def make_rust_material():
    mat, nt, bsdf, coords = _new_material("bake_rust")
    large = _noise(nt, coords, 1.7, 6.0, 0.6)
    medium = _noise(nt, coords, 9.0, 8.0, 0.7)
    fine = _noise(nt, coords, 58.0, 4.0, 0.6)
    chips = _noise(nt, coords, 5.5, 5.0, 0.6, 0.9)
    streak = _noise(nt, coords, 24.0, 3.0, 0.5, 1.5)

    base = _ramp(nt, large, [(0.28, (0.085, 0.028, 0.015)), (0.45, (0.25, 0.07, 0.022)),
                             (0.6, (0.4, 0.125, 0.03)), (0.75, (0.5, 0.18, 0.045))])
    bright = _ramp(nt, medium, [(0.52, (0, 0, 0)), (0.74, (1, 1, 1))])
    color = _mix(nt, bright, base, (0.56, 0.22, 0.055))
    pits = _ramp(nt, streak, [(0.3, (1, 1, 1)), (0.42, (0, 0, 0))])
    color = _mix(nt, _math(nt, "MULTIPLY", pits, 0.55), color, (0.09, 0.035, 0.02))
    grain = _ramp(nt, fine, [(0.25, (0.87, 0.87, 0.87)), (0.75, (1.07, 1.07, 1.07))])
    color = _mix_multiply(nt, color, grain)
    # Flakes of the old paint still clinging to the rust
    chip_mask = _ramp(nt, chips, [(0.635, (0, 0, 0)), (0.66, (1, 1, 1))])
    chip_color = _mix_multiply(nt, (0.15, 0.31, 0.29), grain)
    color = _mix(nt, chip_mask, color, chip_color)

    nt.links.new(color, bsdf.inputs["Base Color"])
    bsdf.inputs["Roughness"].default_value = 0.9
    bsdf.inputs["Metallic"].default_value = 0.0

    height = _math(nt, "ADD", _math(nt, "MULTIPLY", medium, 0.55), _math(nt, "MULTIPLY", fine, 0.45))
    height = _math(nt, "SUBTRACT", height, _math(nt, "MULTIPLY", chip_mask, 0.25))
    bump = nt.nodes.new("ShaderNodeBump")
    bump.inputs["Strength"].default_value = 0.85
    bump.inputs["Distance"].default_value = 0.02
    nt.links.new(height, bump.inputs["Height"])
    nt.links.new(bump.outputs[0], bsdf.inputs["Normal"])
    return mat


def _mix_multiply(nt, a, b):
    m = nt.nodes.new("ShaderNodeMix")
    m.data_type = "RGBA"
    m.blend_type = "MULTIPLY"
    m.inputs[0].default_value = 1.0
    for socket, value in ((m.inputs[6], a), (m.inputs[7], b)):
        if isinstance(value, tuple):
            socket.default_value = (*value, 1.0)
        else:
            nt.links.new(value, socket)
    return m.outputs[2]


def make_clean_material():
    mat, nt, bsdf, coords = _new_material("bake_clean")
    attr = nt.nodes.new("ShaderNodeAttribute")
    attr.attribute_name = "base"
    large = _noise(nt, coords, 2.6, 4.0, 0.55)
    fine = _noise(nt, coords, 46.0, 3.0, 0.5)
    shade = _ramp(nt, large, [(0.3, (0.86, 0.86, 0.86)), (0.7, (1.08, 1.08, 1.08))])
    grain = _ramp(nt, fine, [(0.3, (0.95, 0.95, 0.95)), (0.7, (1.04, 1.04, 1.04))])
    color = _mix_multiply(nt, _mix_multiply(nt, attr.outputs["Color"], shade), grain)
    nt.links.new(color, bsdf.inputs["Base Color"])
    bsdf.inputs["Roughness"].default_value = 0.5
    bsdf.inputs["Metallic"].default_value = 0.0
    return mat


def make_zone_material():
    mat, nt, bsdf, _coords = _new_material("bake_zone")
    attr = nt.nodes.new("ShaderNodeAttribute")
    attr.attribute_name = "zone"
    nt.links.new(attr.outputs["Color"], bsdf.inputs["Base Color"])
    bsdf.inputs["Metallic"].default_value = 0.0
    return mat


def paint_attributes(ob, part):
    """Per-corner colour attributes: 'zone' (exact zone colour) and 'base' (clean finish)."""
    me = ob.data
    zone_attr = me.color_attributes.new("zone", "FLOAT_COLOR", "CORNER")
    base_attr = me.color_attributes.new("base", "FLOAT_COLOR", "CORNER")
    zones = part["zones"]
    for poly in me.polygons:
        z = min(poly.material_index, len(zones) - 1)
        zc = (*ZONE_COLORS[z], 1.0)
        bc = (*zones[z][1][0], 1.0)
        for li in poly.loop_indices:
            zone_attr.data[li].color = zc
            base_attr.data[li].color = bc

# -----------------------------------------------------------------------------
# Baking
# -----------------------------------------------------------------------------

def new_image(name, size, data):
    img = bpy.data.images.new(name, size, size, alpha=False, float_buffer=False, is_data=data)
    return img


def bake(ob, mat, image, bake_type, samples, pass_filter=None, margin=12):
    for slot in ob.material_slots:
        slot.material = mat
    nt = mat.node_tree
    node = nt.nodes["BakeTarget"]
    node.image = image
    for n in nt.nodes:
        n.select = False
    node.select = True
    nt.nodes.active = node
    select_only(ob)
    SCENE.cycles.samples = samples
    kwargs = dict(type=bake_type, margin=margin, margin_type="EXTEND", use_clear=True, target="IMAGE_TEXTURES")
    if pass_filter:
        kwargs["pass_filter"] = pass_filter
    bpy.ops.object.bake(**kwargs)


def pixels(image):
    w, h = image.size
    arr = np.empty(w * h * 4, dtype=np.float32)
    image.pixels.foreach_get(arr)
    return arr.reshape(h, w, 4)


def save_pixels(arr, path, data):
    h, w = arr.shape[:2]
    img = bpy.data.images.new("out", w, h, alpha=False, float_buffer=False, is_data=data)
    out = np.ones((h, w, 4), dtype=np.float32)
    out[:, :, :3] = arr[:, :, :3]
    img.pixels.foreach_set(out.ravel())
    save_image(img, path)
    bpy.data.images.remove(img)


def save_image(img, path):
    img.filepath_raw = path
    img.file_format = "PNG"
    img.save()


def bake_part(name, ob, part, mats):
    size = part["size"]
    zones = part["zones"]
    log("baking", name, "(%d tris, %.1f m2)" % (len(ob.data.polygons), surface_area(ob)))

    # Zone map: bake the zone colours, then snap every texel to the exact colour.
    zone_img = new_image(name + "_zone", 1024, True)
    bake(ob, mats["zone"], zone_img, "DIFFUSE", 1, {"COLOR"}, margin=6)
    zp = pixels(zone_img)[:, :, :3]
    palette = np.array(ZONE_COLORS[:len(zones)], dtype=np.float32)
    covered = zp.max(axis=2) > 0.2
    dist = ((zp[:, :, None, :] - palette[None, None, :, :]) ** 2).sum(axis=3)
    ids = dist.argmin(axis=2)
    zone_rgb = palette[ids] * covered[:, :, None]
    save_pixels(zone_rgb, os.path.join(OUT_BUILD, name + "_zone_full.png"), True)
    save_pixels(zone_rgb, os.path.join(OUT_CLEAN, name + "_zone.png"), True)

    # Clean finish
    clean_img = new_image(name + "_clean", size, False)
    bake(ob, mats["clean"], clean_img, "DIFFUSE", 2, {"COLOR"})
    save_image(clean_img, os.path.join(OUT_CLEAN, name + "_clean.png"))

    # Rust layer
    rust_img = new_image(name + "_rust", size, False)
    bake(ob, mats["rust"], rust_img, "DIFFUSE", 2, {"COLOR"})
    save_image(rust_img, os.path.join(OUT_CLEAN, name + "_rust.png"))
    rust_n = new_image(name + "_rust_normal", 1024, True)
    bake(ob, mats["rust"], rust_n, "NORMAL", 2)
    save_image(rust_n, os.path.join(OUT_CLEAN, name + "_rust_normal.png"))

    # Occlusion / roughness / metallic of the clean finish
    ao_img = new_image(name + "_ao", 1024, True)
    bake(ob, mats["clean"], ao_img, "AO", 48)
    ao = pixels(ao_img)[:, :, 0]
    rough = np.array([z[1][1] for z in zones], dtype=np.float32)[ids]
    metal = np.array([z[1][2] for z in zones], dtype=np.float32)[ids]
    orm = np.stack([np.clip(ao * 1.15, 0.0, 1.0), rough, metal], axis=2)
    save_pixels(orm, os.path.join(OUT_CLEAN, name + "_orm.png"), True)
    for img in (zone_img, clean_img, rust_img, rust_n, ao_img):
        bpy.data.images.remove(img)

# -----------------------------------------------------------------------------
# Export
# -----------------------------------------------------------------------------

def to_godot(p):
    return [round(p[0], 5), round(p[2], 5), round(-p[1], 5)]


def export_obj(ob, path, origin=(0.0, 0.0, 0.0)):
    if any(abs(c) > 1e-9 for c in origin):
        ob.data.transform(Matrix.Translation(-Vector(origin)))
    for poly in ob.data.polygons:
        poly.material_index = 0
    select_only(ob)
    bpy.ops.wm.obj_export(
        filepath=path, export_selected_objects=True, forward_axis="NEGATIVE_Z", up_axis="Y",
        export_materials=False, export_triangulated_mesh=True, export_normals=True, export_uv=True,
        apply_modifiers=True, export_smooth_groups=False, export_object_groups=False,
        export_material_groups=False, export_vertex_groups=False,
    )
    if any(abs(c) > 1e-9 for c in origin):
        ob.data.transform(Matrix.Translation(Vector(origin)))


def render_preview(path, parts, mats):
    for name, ob in parts.items():
        for slot in ob.material_slots:
            slot.material = mats["rust"]
    world = bpy.data.worlds.new("preview")
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs[1].default_value = 0.9
    SCENE.world = world
    sun = bpy.data.objects.new("sun", bpy.data.lights.new("sun", "SUN"))
    sun.data.energy = 3.0
    sun.rotation_euler = (math.radians(55), 0, math.radians(-35))
    SCENE.collection.objects.link(sun)
    cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
    cam.data.lens = 22
    SCENE.collection.objects.link(cam)
    SCENE.camera = cam
    SCENE.render.resolution_x = 1280
    SCENE.render.resolution_y = 720
    SCENE.cycles.samples = 32
    # Open the room toward the camera so the sun can light the machine.
    for o in SCENE.objects:
        if o.name in ("room_brick", "room_ceiling"):
            o.hide_render = True
    views = {"front": ((0.4, -4.4, 2.0), (0.6, 1.5, 2.3)), "side": ((-5.6, -2.4, 3.4), (-0.6, 1.2, 2.2)),
             "back": ((1.2, 4.6, 3.6), (0.4, 1.2, 2.0))}
    for label, (eye, target) in views.items():
        cam.location = eye
        direction = Vector(target) - Vector(eye)
        cam.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
        SCENE.render.filepath = path.replace(".png", "_%s.png" % label)
        bpy.ops.render.render(write_still=True)

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------

def main():
    for d in (OUT_CLEAN, OUT_WORLD, OUT_LADDER, OUT_BUILD):
        os.makedirs(d, exist_ok=True)
    with open(os.path.join(OUT_BUILD, ".gdignore"), "w") as f:
        f.write("")

    SCENE.render.engine = "CYCLES"
    SCENE.cycles.device = "CPU"
    SCENE.cycles.use_denoising = False
    SCENE.cycles.use_adaptive_sampling = False

    parts = {
        "big_gear": build_big_gear(),
        "drive_gear": build_drive_gear(),
        "supports": build_supports(),
        "boiler": build_boiler(),
    }
    room = build_room()
    ladder = build_ladder()

    for name, ob in parts.items():
        split_hollow_regions(ob)
        unwrap(ob, 0.006)
        paint_attributes(ob, PARTS[name])
        log(name, "%d tris, %.2f m2" % (len(ob.data.polygons), surface_area(ob)))
        log("   zones:", zone_areas(ob, PARTS[name]))

    mats = {"rust": make_rust_material(), "clean": make_clean_material(), "zone": make_zone_material()}

    if BAKE:
        world = bpy.data.worlds.new("bake")
        world.light_settings.distance = 1.2
        SCENE.world = world
        for hidden in ("brick", "ceiling", "glass"):
            room[hidden].hide_render = True
        for name, ob in parts.items():
            bake_part(name, ob, PARTS[name], mats)

    if PREVIEW:
        render_preview(PREVIEW, parts, mats)

    for name, ob in parts.items():
        export_obj(ob, os.path.join(OUT_CLEAN, name + ".obj"), PARTS[name]["origin"])
    for name, ob in room.items():
        export_obj(ob, os.path.join(OUT_WORLD, "room_" + name + ".obj"))
    for name, ob in ladder.items():
        export_obj(ob, os.path.join(OUT_LADDER, "ladder_" + name + ".obj"))

    layout = {
        "room_half_size": to_godot((ROOM_X, -ROOM_Y, ROOM_Z)),
        "gear_ratio": BIG_TEETH / SMALL_TEETH,
        "parts": {
            name: {
                "label": PARTS[name]["label"],
                "origin": to_godot(PARTS[name]["origin"]),
                "area": round(surface_area(parts[name]), 2),
                "zones": [[list(ZONE_COLORS[i]), z[0]] for i, z in enumerate(PARTS[name]["zones"])],
            } for name in parts
        },
        "lamps": [to_godot(p) for p in LAMPS],
        "status_lamps": [to_godot(p) for p in STATUS_LAMPS],
        "window_center": to_godot((-ROOM_X, 1.0, 5.1)),
        "ladder": {"height": LADDER_HEIGHT, "base": LADDER_BASE, "top": LADDER_TOP},
    }
    with open(os.path.join(OUT_BUILD, "gearworks_layout.json"), "w") as f:
        json.dump(layout, f, indent=2)
    log("done")


# build_generator.py imports this file for its helpers; only build when this
# is the script Blender was started with.
if __name__ == "__main__":
    main()
