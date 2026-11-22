"""Builds every model and texture of the Generator level (the first level).

    blender --background --python tools/blender/build_generator.py
    blender --background --python tools/blender/build_generator.py -- --no-bake

Writes:
    cleanable/generator/<part>.obj + textures   the generator and its flywheel
    world/generator/room_<material>.obj         the garage (not cleanable)
    tools/build/<part>_zone_full.png            zone maps before the reach pass
    tools/build/generator_layout.json           node positions for the Godot scene

The mesh helpers, the materials and the baking come from build_gearworks.py.
Everything is modelled in Blender space (X right, Y away from the player,
Z up). The OBJ exporter turns that into Godot space: (x, z, -y).

After changing geometry, run the reach pass again:
    godot --path . res://tools/reach_tool.tscn -- --level=generator

Design (see CLAUDE.md): this level teaches the game. One small machine, no
ladder: nothing rusty sits higher than a standing player can clean. The
first zone the player faces is small (the control box), one zone is near the
floor (the skid, for crouching), one is thin (the exhaust, for the narrow
beam), and one is on the far side.
"""

import json
import math
import os
import sys

import bmesh
import bpy
from mathutils import Matrix, Vector

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import build_gearworks as gw  # noqa: E402  (helpers only: it builds nothing when imported)

ROOT = gw.ROOT
OUT_CLEAN = os.path.join(ROOT, "cleanable", "generator")
OUT_WORLD = os.path.join(ROOT, "world", "generator")
gw.OUT_CLEAN = OUT_CLEAN   # bake_part() writes the textures there

SCENE = gw.SCENE
box, cyl, beam, prism, quad, join, union, plain = gw.box, gw.cyl, gw.beam, gw.prism, gw.quad, gw.join, gw.union, gw.plain


def log(*args):
    print("[generator]", *args)
    sys.stdout.flush()

# -----------------------------------------------------------------------------
# Layout (Blender space, metres). The machine stands in the middle of the room,
# its long side toward the player.
# -----------------------------------------------------------------------------

ROOM_X = 4.5      # half width
ROOM_Y = 3.5      # half depth
ROOM_Z = 3.4      # height

RAIL_Y = 0.38                 # skid rails, either side
RAIL_TOP = 0.22
ENGINE_X0, ENGINE_X1 = -1.0, -0.2
ENGINE_TOP = 0.84
ALT_X0, ALT_X1 = 0.02, 1.0    # alternator barrel
ALT_Z = 0.52
ALT_R = 0.3
FLY_C = (-1.26, 0.0, 0.56)    # flywheel centre (its own part: it spins)
FLY_R = 0.34
EXHAUST_TIP = (-1.22, 0.47, 1.0)

# Clean finish per look: colour, roughness, metallic.
GREEN = ((0.07, 0.27, 0.12), 0.46, 0.15)
YELLOW = ((0.78, 0.52, 0.04), 0.42, 0.1)
RED = ((0.55, 0.06, 0.045), 0.4, 0.15)
BLUE = ((0.07, 0.17, 0.33), 0.44, 0.2)
GREY = ((0.4, 0.42, 0.43), 0.5, 0.35)
STEEL, IRON, BRASS = gw.STEEL, gw.IRON, gw.BRASS


def classify_generator(group, c, n):
    if group == 0:
        return "Skid Front Rail" if c.y < 0 else "Skid Back Rail"
    if group == 1:
        front = n.y < -0.5 or (abs(n.y) <= 0.5 and c.y < 0)
        return "Engine Front" if front else "Engine Back"
    if group == 2:
        return "Cylinder Head"
    if group == 3:
        return "Alternator Front" if c.y < 0 else "Alternator Back"
    if group == 4:
        return "End Cap"
    if group == 5:
        return "Fuel Tank"
    if group == 6:
        return "Control Box"
    return "Exhaust"


PARTS = {
    "generator": {
        "label": "Generator",
        "zones": [("Control Box", GREY), ("Fuel Tank", YELLOW), ("Cylinder Head", STEEL),
                  ("Engine Front", GREEN), ("Engine Back", GREEN),
                  ("Alternator Front", BLUE), ("Alternator Back", BLUE), ("End Cap", BRASS),
                  ("Skid Front Rail", IRON), ("Skid Back Rail", IRON), ("Exhaust", STEEL)],
        # Front / back halves meet on the machine's centre line.
        "cuts": [(Vector((0, 0, 0)), Vector((0, 1, 0)))],
        "classify": classify_generator,
        "origin": (0.0, 0.0, 0.0),
        "size": 2048,
    },
    "flywheel": {
        "label": "Flywheel",
        "zones": [("Flywheel", RED)],
        "cuts": [],
        "classify": lambda group, c, n: "Flywheel",
        "origin": FLY_C,
        "size": 1024,
    },
}

# -----------------------------------------------------------------------------
# Cleanable parts
# -----------------------------------------------------------------------------

def bolts(points, axis, length, radius, zone):
    """Hex bolt heads at `points`, sticking out `length` along `axis`."""
    a = Vector(axis)
    return join("bolts", [cyl(Vector(p), Vector(p) + a * length, radius, zone, seg=6) for p in points])


def build_generator():
    # --- skid: two rails and three cross members (group 0) -------------------
    rails = [box((-0.05, s * RAIL_Y, RAIL_TOP / 2), (2.7, 0.14, RAIL_TOP), 0) for s in (-1, 1)]
    cross = [box((x, 0.0, 0.1), (0.12, 0.64, 0.12), 0) for x in (-1.0, 0.0, 1.0)]
    lugs = [box((x, s * RAIL_Y, RAIL_TOP + 0.02), (0.16, 0.1, 0.04), 0) for x in (-1.3, 1.2) for s in (-1, 1)]

    # --- engine block (group 1) ----------------------------------------------
    ex = (ENGINE_X0 + ENGINE_X1) / 2
    block = box((ex, 0.0, (0.16 + ENGINE_TOP) / 2), (ENGINE_X1 - ENGINE_X0, 0.68, ENGINE_TOP - 0.16), 1)
    covers = [box((ex, s * 0.35, 0.52), (0.5, 0.04, 0.4), 1) for s in (-1, 1)]
    cover_bolts = [bolts([(ex + dx, s * 0.37, 0.52 + dz) for dx in (-0.21, 0.21) for dz in (-0.16, 0.16)],
                         (0, s, 0), 0.025, 0.022, 1) for s in (-1, 1)]
    oil_filter = cyl((ex + 0.26, -0.34, 0.32), (ex + 0.26, -0.5, 0.32), 0.06, 1, seg=20)

    # --- cylinder head with cooling ribs (group 2) ---------------------------
    head = box((ex, 0.0, ENGINE_TOP + 0.13), (0.56, 0.48, 0.26), 2)
    ribs = [box((ex + dx, 0.0, ENGINE_TOP + 0.13), (0.035, 0.54, 0.3), 2) for dx in (-0.2, -0.1, 0.0, 0.1, 0.2)]
    plug = cyl((ex + 0.15, -0.1, ENGINE_TOP + 0.26), (ex + 0.15, -0.1, ENGINE_TOP + 0.3), 0.025, 2, seg=12)

    # --- alternator: barrel, bands, coupling, cradle (group 3) ---------------
    barrel = cyl((ALT_X0, 0.0, ALT_Z), (ALT_X1, 0.0, ALT_Z), ALT_R, 3, seg=40)
    bands = [cyl((x, 0.0, ALT_Z), (x + 0.06, 0.0, ALT_Z), ALT_R + 0.015, 3, seg=40) for x in (0.2, 0.76)]
    coupling = cyl((ENGINE_X1 - 0.02, 0.0, ALT_Z), (ALT_X0 + 0.02, 0.0, ALT_Z), 0.2, 3, seg=32)
    cradle = box(((ALT_X0 + ALT_X1) / 2, 0.0, 0.2), (0.7, 0.64, 0.12), 3)

    # --- end cap of the alternator (group 4) ---------------------------------
    cap = cyl((ALT_X1, 0.0, ALT_Z), (ALT_X1 + 0.08, 0.0, ALT_Z), 0.27, 4, seg=40)
    boss = cyl((ALT_X1 + 0.08, 0.0, ALT_Z), (ALT_X1 + 0.14, 0.0, ALT_Z), 0.1, 4, seg=24)
    cap_bolts = bolts([(ALT_X1 + 0.08, 0.2 * math.cos(a), ALT_Z + 0.2 * math.sin(a))
                       for a in (math.radians(d) for d in (30, 90, 150, 210, 270, 330))], (1, 0, 0), 0.02, 0.02, 4)

    # --- fuel tank over the alternator (group 5) -----------------------------
    # Kept low: its top must stay within reach of a standing player.
    tank = box((0.33, 0.0, 0.96), (0.56, 0.5, 0.24), 5)
    saddles = [box((x, 0.0, 0.84), (0.06, 0.4, 0.1), 5) for x in (0.12, 0.54)]
    filler = cyl((0.2, 0.0, 1.08), (0.2, 0.0, 1.105), 0.05, 5, seg=16)

    # --- control box, facing the player (group 6) ----------------------------
    panel = box((0.84, -0.17, 0.96), (0.34, 0.26, 0.44), 6)
    gauges = [cyl((x, -0.30, 1.08), (x, -0.325, 1.08), 0.045, 6, seg=20) for x in (0.76, 0.92)]
    switch = box((0.84, -0.31, 0.93), (0.05, 0.03, 0.08), 6)

    # --- exhaust on the far side: stub, muffler, tail pipe (group 7) ---------
    stub = cyl((ex, 0.2, 1.0), (ex, 0.47, 1.0), 0.04, 7, seg=16)
    muffler = cyl((-0.95, 0.47, 1.0), (-0.25, 0.47, 1.0), 0.1, 7, seg=24)
    tail = cyl((-0.97, 0.47, 1.0), EXHAUST_TIP, 0.035, 7, seg=16)

    tools = (rails[1:] + cross + lugs + [block] + covers + cover_bolts + [oil_filter, head] + ribs + [plug]
             + [barrel] + bands + [coupling, cradle, cap, boss, cap_bolts, tank] + saddles + [filler]
             + [panel] + gauges + [switch, stub, muffler, tail])
    ob = union("generator", rails[0], tools)
    return gw.finalize(gw.refine_zones(ob, PARTS["generator"]))


def ring_x(center, r_out, r_in, x0, x1, zone, seg=48):
    """Tube around the X axis: outer radius r_out, hole r_in, from x0 to x1."""
    cx, cy, cz = center
    bm = bmesh.new()
    loops = []
    for x, r in ((x0, r_out), (x1, r_out), (x1, r_in), (x0, r_in)):
        loops.append([bm.verts.new((x, cy + r * math.cos(math.tau * i / seg), cz + r * math.sin(math.tau * i / seg)))
                      for i in range(seg)])
    for k in range(4):
        a, b = loops[k], loops[(k + 1) % 4]
        for i in range(seg):
            j = (i + 1) % seg
            bm.faces.new((a[i], a[j], b[j], b[i]))
    return gw._finish("ring", bm, zone)


def build_flywheel():
    """Spoked flywheel on the engine's crank. Turns around the X axis through
    FLY_C; one zone."""
    cx, cy, cz = FLY_C
    web = cyl((cx - 0.03, cy, cz), (cx + 0.03, cy, cz), FLY_R - 0.03, 0, seg=48)
    rim = ring_x(FLY_C, FLY_R, FLY_R - 0.07, cx - 0.08, cx + 0.08, 0)
    hub = cyl((cx - 0.1, cy, cz), (cx + 0.1, cy, cz), 0.09, 0, seg=24)
    studs = bolts([(cx - 0.03, cy + 0.17 * math.cos(a), cz + 0.17 * math.sin(a))
                   for a in (math.tau * i / 6 for i in range(6))], (-1, 0, 0), 0.03, 0.022, 0)
    # A counterweight and the crank pin: something to follow with the eye
    # when the wheel turns.
    weight = box((cx - 0.045, cy, cz - 0.19), (0.03, 0.2, 0.09), 0)
    pin = cyl((cx - 0.03, cy, cz + 0.2), (cx - 0.13, cy, cz + 0.2), 0.022, 0, seg=12)
    shaft = cyl((cx + 0.03, cy, cz), (ENGINE_X0 + 0.02, cy, cz), 0.05, 0, seg=20)
    ob = union("flywheel", web, [rim, hub, studs, weight, pin, shaft])
    return gw.finalize(gw.refine_zones(ob, PARTS["flywheel"]))

# -----------------------------------------------------------------------------
# Scenery: a garage
# -----------------------------------------------------------------------------

BULBS = []          # string lights (Blender space), in the order they come on
ZONE_LAMPS = []     # one per zone of the job, on the back wall
WORK_LAMPS = []     # [position, aim] of the two tripod lamps
DOOR_X = 2.6


def build_room():
    X, Y, Z = ROOM_X, ROOM_Y, ROOM_Z
    groups = {name: [] for name in ("floor", "wall", "ceiling", "steel", "wood", "drum", "door", "doorglass", "lampface")}

    groups["floor"].append(quad([(-X, -Y, 0), (X, -Y, 0), (X, Y, 0), (-X, Y, 0)]))
    groups["ceiling"].append(quad([(-X, Y, Z), (X, Y, Z), (X, -Y, Z), (-X, -Y, Z)]))
    groups["wall"] += [
        quad([(-X, Y, 0), (X, Y, 0), (X, Y, Z), (-X, Y, Z)]),        # back
        quad([(X, -Y, 0), (-X, -Y, 0), (-X, -Y, Z), (X, -Y, Z)]),    # front
        quad([(-X, -Y, 0), (-X, Y, 0), (-X, Y, Z), (-X, -Y, Z)]),    # left
        quad([(X, Y, 0), (X, -Y, 0), (X, -Y, Z), (X, Y, Z)]),        # right
    ]

    s, w = groups["steel"], groups["wood"]

    # Corner posts and roof beams
    for x in (-X + 0.1, X - 0.1):
        for y in (-Y + 0.1, Y - 0.1):
            s.append(box((x, y, Z / 2), (0.2, 0.2, Z)))
    for y in (-2.0, 0.0, 2.0):
        s.append(box((0, y, Z - 0.14), (2 * X, 0.16, 0.28)))

    # String lights: a cable looped under the roof beams, a bulb on every drop
    anchors = [(-3.0, -1.5), (0.0, -1.5), (3.0, -1.5), (3.0, 1.5), (0.0, 1.5), (-3.0, 1.5)]
    cable_z = Z - 0.34
    for (x0, y0), (x1, y1) in zip(anchors, anchors[1:]):
        s.append(cyl((x0, y0, cable_z), (x1, y1, cable_z), 0.012, seg=6))
    s.append(cyl((anchors[0][0], anchors[0][1], cable_z), (-X, anchors[0][1], cable_z), 0.012, seg=6))
    for x, y in anchors:
        s.append(cyl((x, y, cable_z), (x, y, cable_z - 0.16), 0.01, seg=6))
        s.append(cyl((x, y, cable_z - 0.16), (x, y, cable_z - 0.23), 0.032, seg=10))
        BULBS.append((x, y, cable_z - 0.28))

    # Workbench with a tool board on the left wall
    by = -0.8
    w.append(box((-X + 0.4, by, 0.9), (0.72, 2.0, 0.06)))
    w.append(box((-X + 0.4, by, 0.3), (0.62, 1.8, 0.04)))
    for dy in (-0.92, 0.92):
        for dx in (-0.3, 0.3):
            s.append(box((-X + 0.4 + dx, by + dy, 0.45), (0.06, 0.06, 0.9)))
    s.append(box((-X + 0.42, by - 0.5, 1.03), (0.42, 0.22, 0.2)))                 # toolbox
    s.append(box((-X + 0.5, by + 0.6, 0.99), (0.16, 0.2, 0.12)))                  # vice
    s.append(box((-X + 0.5, by + 0.6, 1.08), (0.22, 0.06, 0.07)))
    w.append(box((-X + 0.03, by, 1.75), (0.04, 1.7, 0.8)))                        # tool board
    for i, length in enumerate((0.5, 0.42, 0.34, 0.26)):
        s.append(box((-X + 0.06, by - 0.6 + i * 0.16, 1.82), (0.02, 0.05, length)))
    s.append(beam((-X + 0.06, by + 0.2, 1.5), (-X + 0.06, by + 0.7, 1.95), 0.02, 0.06))

    # Shelves with cans and boxes on the right wall
    sy0, sy1 = 0.3, 2.3
    for y in (sy0, sy1):
        for x in (X - 0.08, X - 0.56):
            s.append(box((x, y, 1.0), (0.05, 0.05, 2.0)))
    for z in (0.5, 1.15, 1.8):
        w.append(box((X - 0.32, (sy0 + sy1) / 2, z), (0.52, sy1 - sy0 + 0.1, 0.04)))
    d = groups["drum"]
    for x, y, z, r, h in ((X - 0.3, 0.6, 0.52, 0.1, 0.24), (X - 0.34, 0.9, 0.52, 0.08, 0.2), (X - 0.3, 1.9, 1.17, 0.11, 0.26),
                          (X - 0.36, 1.55, 1.17, 0.07, 0.18), (X - 0.3, 0.7, 1.82, 0.09, 0.22)):
        d.append(cyl((x, y, z), (x, y, z + h), r, seg=16))
    w.append(box((X - 0.33, 1.6, 0.66), (0.4, 0.5, 0.28)))
    w.append(box((X - 0.33, 1.2, 1.3), (0.36, 0.34, 0.26)))

    # Oil drums in the back left corner, crates in the front right
    for x, y in ((-3.75, 2.85), (-3.05, 3.0)):
        d.append(cyl((x, y, 0.0), (x, y, 0.88), 0.29, seg=24))
        s.append(cyl((x, y, 0.88), (x, y, 0.9), 0.3, seg=24))
    w.append(box((3.7, -2.8, 0.3), (0.8, 0.7, 0.6)))
    w.append(box((3.75, -2.75, 0.82), (0.55, 0.5, 0.44)))
    w.append(box((2.95, -3.0, 0.22), (0.5, 0.5, 0.44)))

    # Conduit on the back wall, down to the door
    s.append(cyl((-X, Y - 0.05, 2.75), (DOOR_X + 0.75, Y - 0.05, 2.75), 0.025, seg=8))
    s.append(cyl((DOOR_X + 0.75, Y - 0.05, 2.75), (DOOR_X + 0.75, Y - 0.05, 1.3), 0.025, seg=8))
    s.append(box((DOOR_X + 0.75, Y - 0.06, 1.25), (0.14, 0.08, 0.2)))

    # Door to the machine room, on the back wall. Its window lights up last.
    groups["door"].append(box((DOOR_X, Y - 0.04, 1.02), (0.95, 0.06, 2.04)))
    groups["doorglass"].append(box((DOOR_X, Y - 0.074, 1.52), (0.52, 0.012, 0.62)))
    for dx in (-0.53, 0.53):
        s.append(box((DOOR_X + dx, Y - 0.05, 1.06), (0.1, 0.1, 2.12)))
    s.append(box((DOOR_X, Y - 0.05, 2.14), (1.16, 0.1, 0.1)))
    s.append(box((DOOR_X, Y - 0.03, 2.42), (1.1, 0.04, 0.26)))                    # sign plate
    s.append(box((DOOR_X - 0.36, Y - 0.085, 1.02), (0.04, 0.05, 0.16)))           # handle

    # Zone lamps: a row on the back wall, one for every zone of the job
    count = sum(len(part["zones"]) for part in PARTS.values())
    spacing = 0.16
    lz = 2.2
    s.append(box((-0.6, Y - 0.03, lz), (count * spacing + 0.24, 0.05, 0.36)))
    for i in range(count):
        lx = -0.6 + (i - (count - 1) / 2) * spacing
        s.append(cyl((lx, Y - 0.055, lz), (lx, Y - 0.075, lz), 0.058, seg=16))
        ZONE_LAMPS.append((lx, Y - 0.085, lz))

    # Two tripod work lamps, the only light until the generator runs
    def tripod(x, y, aim):
        head = Vector((x, y, 1.95))
        for i in range(3):
            a = math.tau * i / 3 + 0.4
            s.append(beam((x, y, 1.05), (x + 0.5 * math.cos(a), y + 0.5 * math.sin(a), 0.0), 0.03, 0.03))
        s.append(cyl((x, y, 0.6), (x, y, 1.85), 0.022, seg=8))
        to = Vector(aim) - head
        yaw = math.atan2(to.y, to.x)
        pitch = math.atan2(-to.z, math.hypot(to.x, to.y))
        rot = Matrix.Rotation(yaw, 3, "Z") @ Matrix.Rotation(pitch, 3, "Y")
        s.append(box(head, (0.12, 0.34, 0.22), 0, rot))
        forward = to.normalized()
        groups["lampface"].append(box(head + forward * 0.066, (0.012, 0.3, 0.18), 0, rot))
        WORK_LAMPS.append((tuple(head + forward * 0.1), tuple(aim)))

    tripod(-2.3, -2.3, (-0.2, 0.0, 0.6))
    tripod(2.2, 2.3, (0.3, 0.0, 0.6))

    out = {}
    for name, objs in groups.items():
        ob = join("room_" + name, [plain(o) for o in objs])
        ob.data.materials.clear()
        if name not in ("floor", "wall", "ceiling"):
            gw.finalize(ob, bevel=0.0, drop_floor=False)
        out[name] = ob
    return out

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------

def main():
    for folder in (OUT_CLEAN, OUT_WORLD, gw.OUT_BUILD):
        os.makedirs(folder, exist_ok=True)
    with open(os.path.join(gw.OUT_BUILD, ".gdignore"), "w") as f:
        f.write("")

    SCENE.render.engine = "CYCLES"
    SCENE.cycles.device = "CPU"
    SCENE.cycles.use_denoising = False
    SCENE.cycles.use_adaptive_sampling = False

    parts = {"generator": build_generator(), "flywheel": build_flywheel()}
    room = build_room()

    for name, ob in parts.items():
        gw.split_hollow_regions(ob)
        gw.unwrap(ob, 0.006)
        gw.paint_attributes(ob, PARTS[name])
        log(name, "%d tris, %.2f m2" % (len(ob.data.polygons), gw.surface_area(ob)))
        log("   zones:", gw.zone_areas(ob, PARTS[name]))

    mats = {"rust": gw.make_rust_material(), "clean": gw.make_clean_material(), "zone": gw.make_zone_material()}

    if gw.BAKE:
        world = bpy.data.worlds.new("bake")
        world.light_settings.distance = 1.2
        SCENE.world = world
        for name, ob in room.items():
            ob.hide_render = name != "floor"
        for name, ob in parts.items():
            gw.bake_part(name, ob, PARTS[name], mats)

    for name, ob in parts.items():
        gw.export_obj(ob, os.path.join(OUT_CLEAN, name + ".obj"), PARTS[name]["origin"])
    for name, ob in room.items():
        gw.export_obj(ob, os.path.join(OUT_WORLD, "room_" + name + ".obj"))

    layout = {
        "room_half_size": gw.to_godot((ROOM_X, -ROOM_Y, ROOM_Z)),
        "parts": {
            name: {
                "label": PARTS[name]["label"],
                "origin": gw.to_godot(PARTS[name]["origin"]),
                "area": round(gw.surface_area(parts[name]), 2),
                "zones": [[list(gw.ZONE_COLORS[i]), z[0]] for i, z in enumerate(PARTS[name]["zones"])],
            } for name in parts
        },
        "bulbs": [gw.to_godot(p) for p in BULBS],
        "zone_lamps": [gw.to_godot(p) for p in ZONE_LAMPS],
        "work_lamps": [[gw.to_godot(pos), gw.to_godot(aim)] for pos, aim in WORK_LAMPS],
        "door_glass": gw.to_godot((DOOR_X, ROOM_Y - 0.074, 1.52)),
        "exhaust_tip": gw.to_godot(EXHAUST_TIP),
    }
    with open(os.path.join(gw.OUT_BUILD, "generator_layout.json"), "w") as f:
        json.dump(layout, f, indent=2)
    log("done")


main()
