#!/usr/bin/env python3
"""Translates Burn-My-Windows GLSL effect shaders into Metal Shading Language.

Each effect becomes `namespace bmw::<id> { struct Effect { ... } }`: GLSL's global
uniforms become struct members, its functions become member functions (so they can
read the uniforms), and `main` becomes `run`. Helpers from common.glsl that don't
read any uniform are emitted once as free functions in `namespace bmw`.

Usage: translate.py <shader dir> <output.swift>
"""
import re
import sys

STANDARD = ['uForOpening', 'uIsFullscreen', 'uProgress', 'uDuration', 'uSize', 'uPadding',
            'iTexCoord', 'uTexture', 'uLayer', 'uLayerSize', 'uTexRect']

EFFECTS = [  # (file, Swift/Metal id)
    ('apparition', 'Apparition'), ('aura-glow', 'AuraGlow'), ('broken-glass', 'BrokenGlass'),
    ('doom', 'Doom'), ('energize-a', 'EnergizeA'), ('energize-b', 'EnergizeB'),
    ('hexagon', 'Hexagon'), ('morph', 'Morph'), ('paint-brush', 'PaintBrush'),
    ('pixel-wheel', 'PixelWheel'), ('pixel-wipe', 'PixelWipe'), ('snap', 'Snap'),
    ('team-rocket', 'TeamRocket'), ('tv', 'TVEffect'), ('venetian-blinds', 'VenetianBlinds'),
    ('wisps', 'Wisps'),
]

TYPE_MAP = [(r'\bvec([234])\b', r'float\1'), (r'\bivec([234])\b', r'int\1'),
            (r'\bbvec([234])\b', r'bool\1'), (r'\bmat([234])\b', r'float\1x\1')]


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    return re.sub(r'//[^\n]*', '', text)


def replace_array_ctors(s):
    """GLSL `float2[](a, b)` -> `{a, b}`."""
    out, i = '', 0
    pattern = re.compile(r'\b\w+\[\d*\]\s*\(')
    while True:
        m = pattern.search(s, i)
        if not m:
            return out + s[i:]
        out += s[i:m.start()] + '{'
        depth, j = 1, m.end()
        while depth:
            depth += {'(': 1, ')': -1}.get(s[j], 0)
            j += 1
        out += s[m.end():j - 1] + '}'
        i = j


def translate(s, aux_textures):
    for a, b in TYPE_MAP:
        s = re.sub(a, b, s)
    for name in aux_textures:
        s = re.sub(r'\btexture(?:2D)?\s*\(\s*%s\s*,' % name, '%s.sample(bmwAuxSampler,' % name, s)
    s = re.sub(r'\btexture(?:2D)?\s*\(\s*(\w+)\s*,', r'\1.sample(bmwSampler,', s)
    s = re.sub(r'\bmod\s*\(', 'bmwMod(', s)
    s = re.sub(r'\batan\s*\(', 'bmwAtan(', s)
    s = re.sub(r'\binversesqrt\b', 'rsqrt', s)
    s = re.sub(r'\bdFdx\b', 'dfdx', s)
    s = re.sub(r'\bdFdy\b', 'dfdy', s)
    s = re.sub(r'\.st\b', '.xy', s)
    s = re.sub(r'\.s\b', '.x', s)
    s = re.sub(r'\.t\b', '.y', s)
    s = re.sub(r'\binout\s+(\w+)\s+(\w+)', r'thread \1& \2', s)
    s = re.sub(r'(?<![\w.])out\s+(\w+)\s+(\w+)', r'thread \1& \2', s)
    s = replace_array_ctors(s)
    return s


def items(text):
    """Top-level items: ('fn', name, code), ('decl', None, code) or ('pp', None, line)."""
    result, i, n = [], 0, len(text)
    while i < n:
        if text[i].isspace():
            i += 1
            continue
        if text[i] == '#':
            j = text.find('\n', i)
            j = n if j < 0 else j
            result.append(('pp', None, text[i:j]))
            i = j
            continue
        j, depth = i, 0
        while j < n:
            c = text[j]
            if c == '{':
                depth += 1
            elif c == '}':
                depth -= 1
                if depth == 0:
                    j += 1
                    break
            elif c == ';' and depth == 0:
                j += 1
                break
            j += 1
        code = text[i:j].strip()
        m = re.match(r'([\w<>]+)\s+(\w+)\s*\(', code)
        if code.endswith('}') and m and not code.startswith(('struct', 'const')):
            result.append(('fn', m.group(2), code))
        else:
            result.append(('decl', None, code))
        i = j
    return result


def common_parts(path):
    text = open(path).read()
    start = text.index('// A simple blur function')
    body = strip_comments(text[start:])
    members, free = [], []
    uses_uniform = re.compile(r'\b(%s|getInputColor)\b' % '|'.join(STANDARD))
    for kind, name, code in items(body):
        if kind != 'fn':
            free.append(code)
            continue
        code = translate(code, [])
        (members if uses_uniform.search(code) else free).append(code)
    return members, free


def effect_parts(path, fn_id):
    text = strip_comments(open(path).read())
    uniforms, consts, functions, pp, globals_ = [], [], [], [], []
    aux = re.findall(r'uniform\s+sampler2D\s+(\w+)\s*;', text)
    for kind, name, code in items(text):
        if kind == 'pp':
            pp.append(code)
        elif kind == 'fn':
            code = translate(code, aux)
            if name == 'main':
                code = re.sub(r'^void\s+main\s*\(\s*\)', 'void run()', code)
            functions.append(code)
        else:
            m = re.match(r'uniform\s+(\w+)\s+(\w+)\s*;', code)
            if m:
                uniforms.append((m.group(1), m.group(2)))
            elif re.match(r'[\w<>]+\s+\w+\s*\([^)]*\)\s*;$', code):
                continue  # forward declaration: member functions don't need one
            elif code.startswith('const '):
                consts.append(translate(code, aux))
            else:
                globals_.append(translate(code, aux))  # a GLSL global: a struct member here
    return uniforms, consts, functions, pp, aux, globals_


HAND_FIXES = [
    # Morph is a layered effect: its layer is the window plus a margin, and the
    # window's own texture sits at uFrameRect inside it. Only the window layer is
    # drawn (the "surface" layer needs a capture of what's behind the window).
    ('    e.uStrength = p[4].x;\n', '''    e.uStrength = p[4].x;
    e.uLayerSize = e.uFrameRect.zw + 2.0 * e.uFrameRect.xy; // hand fix: Morph's layer
    e.uTexRect = float4(0.0, 0.0, e.uLayerSize);
    e.uSize = e.uLayerSize;
    e.bmwWindowRect = float4(e.uFrameRect.xy / e.uLayerSize, e.uFrameRect.zw / e.uLayerSize);
'''),
    # GLSL's vector == is true when every component is equal; Metal's is per component.
    ('if (s <= 0.0 || flow == float2(0.0)) {', 'if (s <= 0.0 || all(flow == float2(0.0))) { // hand fix: vector =='),
]

METAL_TYPE = {'float': 'float', 'vec2': 'float2', 'vec3': 'float3', 'vec4': 'float4',
              'bool': 'bool', 'int': 'int', 'sampler2D': 'texture2d<float>'}
COMPONENT = {'float': '.x', 'vec2': '.xy', 'vec3': '.xyz', 'vec4': ''}


def indent(code, by):
    return '\n'.join((by + line) if line.strip() else '' for line in code.split('\n'))


def main():
    shader_dir, out_path = sys.argv[1], sys.argv[2]
    members, free = common_parts(shader_dir + '/common.glsl')
    member_code = '\n\n'.join(members)
    metal = ['''// MARK: - Burn-My-Windows ports
//
// Translated from Burn-My-Windows' GLSL shaders (resources/shaders/*.frag and
// common.glsl), GPL-3.0-or-later, (c) Simon Schneegans. Each effect is a struct whose
// members are the GLSL uniforms; its functions are member functions; main() is run().
// Generated by translate.py, then fixed by hand where noted.

namespace bmw {

template <typename T, typename U> inline T bmwMod(T x, U y) { return x - y * floor(x / y); }
inline float bmwAtan(float y, float x) { return atan2(y, x); }
inline float bmwAtan(float x) { return atan(x); }
template <typename T> inline auto lessThan(T a, T b) { return a < b; }
template <typename T> inline auto lessThanEqual(T a, T b) { return a <= b; }
template <typename T> inline auto greaterThan(T a, T b) { return a > b; }
template <typename T> inline auto greaterThanEqual(T a, T b) { return a >= b; }
constexpr sampler bmwSampler(address::clamp_to_zero, filter::linear);
constexpr sampler bmwAuxSampler(address::repeat, filter::linear);
''', '\n\n'.join(free), '''
#define BMW_STANDARD_MEMBERS \\
    bool uForOpening; bool uIsFullscreen; float uProgress; float uDuration; \\
    float2 uSize; float uPadding; float2 iTexCoord; texture2d<float> uTexture; \\
    float uLayer; float2 uLayerSize; float4 uTexRect; float4 bmwOut; \\
    /* Where the window texture sits in iTexCoord space (origin, size): the whole */ \\
    /* area, except for Morph, whose layer is larger than the window. */ \\
    float4 bmwWindowRect; \\
    float4 getInputColor(float2 coords) { \\
        return uTexture.sample(bmwSampler, (coords - bmwWindowRect.xy) / bmwWindowRect.zw); \\
    } \\
    void setOutputColor(float4 c) { bmwOut = c; } \\
    float2 getLayerPx() { return uTexRect.xy + iTexCoord * uTexRect.zw; } \\
    float4 getLayerColor(float2 p) { \\
        p = clamp(p, float2(0.5), uLayerSize - 0.5); \\
        return getInputColor((p - uTexRect.xy) / uTexRect.zw); \\
    }
''']
    swift_uniforms = []
    for file, fn_id in EFFECTS:
        uniforms, consts, functions, pp, aux, globals_ = effect_parts('%s/%s.frag' % (shader_dir, file), fn_id)
        fields = '\n'.join('    %s %s;' % (METAL_TYPE[t], n) for t, n in uniforms)
        fields += ''.join('\n    ' + g for g in globals_)
        body = '\n\n'.join(functions)
        metal.append('// MARK: %s (%s.frag)\n\nnamespace %s {\n\n%s\n\n%s\n\nstruct Effect {\n    BMW_STANDARD_MEMBERS\n%s\n\n%s\n\n%s\n};\n\n} // namespace %s\n' % (
            fn_id, file, fn_id, '\n'.join(pp), '\n'.join('constant ' + c[len('const '):] if c.startswith('const ') else c for c in consts),
            fields, indent(member_code, '    '), indent(body, '    '), fn_id))
        assigns = []
        values = [u for u in uniforms if u[0] != 'sampler2D']
        for slot, (t, n) in enumerate(values, start=1):
            if t == 'bool':
                assigns.append('    e.%s = p[%d].x > 0.5;' % (n, slot))
            elif t == 'int':
                assigns.append('    e.%s = int(p[%d].x);' % (n, slot))
            else:
                assigns.append('    e.%s = p[%d]%s;' % (n, slot, COMPONENT[t]))
        for t, n in uniforms:
            if t == 'sampler2D':
                assigns.append('    e.%s = aux;' % n)
        swift_uniforms.append((fn_id, [n for _, n in values]))
        metal.append('''} // namespace bmw

fragment float4 bmw%sFragment(VertexOut in [[stage_in]],
                              texture2d<float> tex [[texture(0)]],
                              texture2d<float> aux [[texture(1)]],
                              constant Uniforms &u [[buffer(0)]],
                              constant float4 *p [[buffer(1)]]) {
    bmw::%s::Effect e;
    e.uForOpening = p[0].x > 0.5;
    e.uIsFullscreen = false;
    e.uProgress = u.progress;
    e.uDuration = p[0].y;
    e.uSize = p[0].zw;
    e.uPadding = 0.0;
    e.iTexCoord = in.uv;
    e.uTexture = tex;
    e.uLayer = 1.0;
    e.bmwWindowRect = float4(0.0, 0.0, 1.0, 1.0);
    e.bmwOut = float4(0.0);
%s
    e.run();
    // BMW works in straight alpha, written clamped; premultiply for the compositor.
    float a = clamp(e.bmwOut.a, 0.0, 1.0);
    return float4(clamp(e.bmwOut.rgb, 0.0, 1.0) * a, a);
}

namespace bmw {
''' % (fn_id, fn_id, '\n'.join(assigns)))
    metal.append('} // namespace bmw\n')
    source = '\n'.join(metal)
    # Hand fixes, where GLSL and Metal differ beyond what the rules above cover.
    for old, new in HAND_FIXES:
        assert source.count(old) == 1, old
        source = source.replace(old, new)

    swift = ['// Generated by translate.py from Burn-My-Windows\' shaders (GPL-3.0-or-later,',
             '// (c) Simon Schneegans), then fixed by hand where marked. See Docs/BURN_MY_WINDOWS.md.',
             '',
             '/// The Burn-My-Windows effect shaders, ported to Metal. Compiled together with',
             '/// ShaderSource (they use its VertexOut and Uniforms).',
             'enum BMWShaderSource {',
             '    static let metalSource = #"""',
             indent(source, '    '),
             '    """#',
             '',
             '    /// Each effect\'s shader uniforms, in buffer(1) slot order from slot 1 (slot 0',
             '    /// holds opening, duration and the window size).',
             '    static let uniforms: [String: [String]] = [']
    for fn_id, names in swift_uniforms:
        swift.append('        "%s": [%s],' % (fn_id, ', '.join('"%s"' % n for n in names)))
    swift += ['    ]', '}', '']
    open(out_path, 'w').write('\n'.join(swift))


main()
