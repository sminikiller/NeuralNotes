"""Build NeuralNotes' offline slide renderer from a pinned DeckCraft checkout.

Requires Rust 1.95.0 with wasm32-unknown-unknown, Git, and Binaryen 132 wasm-opt.
Run from the repository root with the command shown by --help.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from urllib.request import urlretrieve

ROOT = Path(__file__).resolve().parents[2]
DECKCRAFT = "99f845c691382f9d6e38d224cd19b617ac49096d"
FONT_REV = "16bbfc3d451fad51971ca3f2a28c1e69e279b67c"
FONTS = [
    ("liberation-sans", "LiberationSans"), ("liberation-serif", "LiberationSerif"),
    ("carlito", "Carlito"), ("caladea", "Caladea"),
]
API = {b"memory", b"reserve_input", b"prepare", b"render", b"output_pointer"}


def read_uleb(data, offset):
    value, shift = 0, 0
    while True:
        byte = data[offset]
        offset += 1
        value |= (byte & 127) << shift
        if byte < 128:
            return value, offset
        shift += 7


def uleb(value):
    encoded = bytearray()
    while value >= 128:
        encoded.append((value & 127) | 128)
        value >>= 7
    return bytes(encoded) + bytes([value])


def retain_bridge_exports(source):
    """Prune unused wasm-bindgen metadata before Binaryen strips dead code."""
    assert source[:8] == b"\x00asm\x01\x00\x00\x00"
    output = bytearray(source[:8])
    cursor = 8
    while cursor < len(source):
        kind = source[cursor]
        size, start = read_uleb(source, cursor + 1)
        end = start + size
        payload = source[start:end]
        if kind == 7:
            count, index = read_uleb(payload, 0)
            entries = []
            for _ in range(count):
                length, name_start = read_uleb(payload, index)
                name_end = name_start + length
                _, next_entry = read_uleb(payload, name_end + 1)
                if payload[name_start:name_end] in API:
                    entries.append(payload[index:next_entry])
                index = next_entry
            assert len(entries) == len(API)
            payload = uleb(len(entries)) + b"".join(entries)
        if kind:
            output.extend(bytes([kind]) + uleb(len(payload)) + payload)
        cursor = end
    return output


def build(work, optimizer, existing=False):
    upstream = work / "upstream"
    fonts = work / "metric-fonts"
    if not existing:
        subprocess.run(["git", "clone", "--depth", "1", "--branch", "v0.20.0",
                        "https://github.com/storytold/deckcraft.git", str(upstream)], check=True)
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=upstream, text=True).strip()
    if revision != DECKCRAFT:
        raise SystemExit(f"Unexpected DeckCraft revision {revision}")
    source = ROOT / "tools/slide_renderer"
    bridge = upstream / "crates/neuralnotes-slide-bridge"
    for package_file in ("Cargo.toml", "src/lib.rs"):
        destination = bridge / package_file
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source / package_file, destination)
    for folder, name in FONTS:
        location = fonts / folder
        location.mkdir(parents=True, exist_ok=True)
        for style in ("Regular", "Bold", "Italic", "BoldItalic"):
            file = f"{name}-{style}.ttf"
            if not (location / file).exists():
                urlretrieve(f"https://raw.githubusercontent.com/storytold/craft-fonts/{FONT_REV}/fonts/{folder}/{file}",
                            location / file)
    # Add only the local bridge entry to DeckCraft's pinned dependency lock.
    # Do not let Cargo re-resolve third-party dependencies on a fresh checkout.
    lock = upstream / "Cargo.lock"
    original_lock = subprocess.check_output(["git", "show", "HEAD:Cargo.lock"], cwd=upstream)
    boundary = b'[[package]]\nname = "new_debug_unreachable"'
    if boundary not in original_lock:
        raise SystemExit("Unexpected upstream lock layout")
    bridge_lock = b"""[[package]]
name = "neuralnotes-slide-bridge"
version = "0.1.0"
dependencies = [
 "deckcraft-anim",
 "deckcraft-fonts",
 "deckcraft-model",
 "deckcraft-pdf",
 "deckcraft-ppt",
 "deckcraft-pptx",
]

"""
    lock.write_bytes(original_lock.replace(boundary, bridge_lock + boundary, 1))
    env = dict(os.environ, NN_SLIDE_FONTS=str(fonts), CARGO_PROFILE_RELEASE_LTO="false",
               CARGO_PROFILE_RELEASE_STRIP="true", CARGO_NET_GIT_FETCH_WITH_CLI="true")
    cargo_home = Path(env.get("CARGO_HOME", Path.home() / ".cargo")).resolve()
    env["CARGO_ENCODED_RUSTFLAGS"] = "\x1f".join([
        f"--remap-path-prefix={cargo_home}=/cargo",
        f"--remap-path-prefix={work}=/renderer",
    ])
    subprocess.run(["cargo", "+1.95.0", "build", "--locked", "--release", "--target",
                    "wasm32-unknown-unknown", "-p", "neuralnotes-slide-bridge"], cwd=upstream, env=env, check=True)
    raw = upstream / "target/wasm32-unknown-unknown/release/neuralnotes_slide_bridge.wasm"
    pruned = work / "pruned.wasm"
    pruned.write_bytes(retain_bridge_exports(raw.read_bytes()))
    output = ROOT / "NeuralNotes/Resources/presentation-renderer.wasm"
    subprocess.run([*optimizer, "--all-features", "-O2", str(pruned), "-o", str(output)], check=True)
    subprocess.run(["node", "-e", """const fs = require('node:fs');
const module = new WebAssembly.Module(fs.readFileSync(process.argv[1]));
if (WebAssembly.Module.imports(module).length) process.exit(1);""", str(output)], check=True)
    print(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--optimizer", nargs="+", required=True, help="command for Binaryen 132, e.g. wasm-opt")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="neuralnotes-deckcraft-") as directory:
        build(Path(directory), args.optimizer)
