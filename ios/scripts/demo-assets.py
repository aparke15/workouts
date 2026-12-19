"""Pack only the rig.json GLBs and zlib motion tracks. No dependencies or network."""
import argparse
import hashlib
import json
import plistlib
from pathlib import Path
import struct
import zlib

ROOT = Path(__file__).resolve().parents[2]
DEST = ROOT / 'ios/WorkoutGuy/ExerciseDemo'
RIG = json.loads((ROOT / 'src/data/howtos/rig.json').read_text())


def original(name, size):
    data = (ROOT / 'public/exercise-media' / name).read_bytes()
    assert len(data) == size and hashlib.sha256(data).hexdigest()[:16] == name.split('.')[1], name
    return data


def model(blob, actor=False):
    magic, version, length, count, chunk = struct.unpack_from('<4s4I', blob)
    assert (magic, version, length, chunk) == (b'glTF', 2, len(blob), 0x4e4f534a)
    doc = json.loads(blob[20:20+count])
    data = blob[28+count:]

    def values(i, kind, component):
        acc = doc['accessors'][i]
        view = doc['bufferViews'][acc['bufferView']]
        assert acc['componentType'] == component and acc['type'] == kind and 'sparse' not in acc
        lanes = dict(VEC2=2, VEC3=3, VEC4=4, MAT4=16, SCALAR=1)[kind]
        fmt = '<' + str(lanes) + {5120:'b', 5121:'B', 5122:'h', 5123:'H', 5126:'f'}[component]
        stride = view.get('byteStride', struct.calcsize(fmt))
        offset = view.get('byteOffset', 0) + acc.get('byteOffset', 0)
        return [struct.unpack_from(fmt, data, offset+j*stride) for j in range(acc['count'])]

    meshes = []
    for mesh in doc['meshes']:
        primitive, = mesh['primitives']
        assert primitive.get('mode', 4) == 4
        attr = primitive['attributes']
        pos = values(attr['POSITION'], 'VEC3', 5122)
        normal = values(attr['NORMAL'], 'VEC3', 5120)
        if actor:
            uv = values(attr['TEXCOORD_0'], 'VEC2', 5122)
            channels = values(attr['JOINTS_0'], 'VEC4', 5121)
            weights = values(attr['WEIGHTS_0'], 'VEC4', 5121)
            assert all(max(c) < 17 for c in channels)
            assert all(sum(w) == 255 and w[2:] == (0, 0) for w in weights)
        else:
            channels = values(attr['COLOR_0'], 'VEC4', 5121)
            uv, weights = [(0, 0)] * len(pos), [(0, 0, 0, 0)] * len(pos)
        # Same packed 24-byte vertex as DemoShaders. Keep the quantized values.
        vertices = b''.join(struct.pack('<4h4b2h8B', *p, 0, *n, 0, *t, *c, *w)
                            for p, n, t, c, w in zip(pos, normal, uv, channels, weights, strict=True))
        indices = values(primitive['indices'], 'SCALAR', 5123)
        assert len(indices) % 3 == 0 and all(i < len(pos) for i, in indices)
        meshes.append(dict(vertices=vertices, indices=b''.join(struct.pack('<H', i) for i, in indices)))

    if actor:
        skin, = doc['skins']
        assert skin['joints'] == list(range(17))
        nodes = doc['nodes'][:17]
        for node, mat in zip(nodes, values(skin['inverseBindMatrices'], 'MAT4', 5126), strict=True):
            assert mat[:12] == (2,0,0,0,0,2,0,0,0,0,2,0) and mat[15] == 1
            assert 'rotation' not in node and 'scale' not in node
            node['inverse'] = mat[12:15]
    else:
        nodes = doc['nodes']
    parents = {c:i for i, node in enumerate(nodes) for c in node.get('children', [])}
    for i, node in enumerate(nodes):
        assert parents.get(i, -1) < i and 'matrix' not in node
        # PropertyListDecoder only accepts values exactly representable as Float.
        for k in ('translation', 'rotation', 'scale'):
            if k in node:
                node[k] = [struct.unpack('<f', struct.pack('<f', x))[0] for x in node[k]]
        node.pop('children', None)
        node['parent'] = parents.get(i, -1)

    channels = []
    if 'animations' in doc:
        clip, = doc['animations']
        for line in clip['channels']:
            s = clip['samplers'][line['sampler']]
            assert s.get('interpolation', 'LINEAR') == 'LINEAR'
            target = line['target']
            times = [t for t, in values(s['input'], 'SCALAR', 5126)]
            assert len(times) > 1 and all(a < b for a, b in zip(times, times[1:]))
            path = target['path']
            assert path in ('rotation','translation','scale')
            samples = values(s['output'], 'VEC4' if path == 'rotation' else 'VEC3', 5126)
            assert len(times) == len(samples)
            channels.append(dict(node=target['node'], path=path, times=times,
                                 samples=[list(v) + [0] * (4-len(v)) for v in samples]))
    return plistlib.dumps(dict(nodes=nodes, meshes=meshes, channels=channels), fmt=plistlib.FMT_BINARY)


def pack():
    archive = bytearray()

    def store(data):
        item = dict(offset=len(archive), count=len(data), digest=hashlib.sha256(data).hexdigest())
        archive.extend(data)
        return item

    actor = store(model(original(RIG['mannequin'], RIG['mannequinBytes']), True))
    hardware = {k:store(model(original(p['file'], p['bytes']))) for k,p in RIG['props'].items()}
    demos = {}
    for key, entry in RIG['demos'].items():
        motion = original(entry['track'], entry['trackBytes'])
        raw = motion[2:-4]  # NSData's zlib decoder takes raw DEFLATE.
        assert zlib.decompress(raw, -15) == zlib.decompress(motion)
        assert json.loads(zlib.decompress(motion))['version'] == 2
        demos[key] = dict(track=store(raw), props=entry['props'], variant=entry.get('variant'))
    data = dict(actor=actor, hardware=hardware, demos=demos)
    return {'demo-index.json': (json.dumps(data, sort_keys=True, indent=2)+'\n').encode(),
            'demo-media.bin': archive}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write', action='store_true')
    args = parser.parse_args()
    for filename, content in pack().items():
        path = DEST / filename
        if args.write:
            path.write_bytes(content)
        elif path.read_bytes() != content:
            raise SystemExit(f'{filename} drifted. Inspect rig.json and regenerate with --write.')
        print(filename, len(content))
