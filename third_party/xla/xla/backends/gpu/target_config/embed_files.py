#!/usr/bin/env python3
"""Embeds input files as C++ string accessors."""

import argparse
import pathlib
import re


def _safe_stem(path):
  return re.sub(r"[^a-zA-Z0-9_]", "_", pathlib.Path(path).stem)


def _write_byte_array(out, name, data):
  out.write(f"static const unsigned char {name}[] = {{\n")
  for offset in range(0, len(data), 12):
    chunk = data[offset:offset + 12]
    out.write("    " + ", ".join(f"0x{byte:02x}" for byte in chunk))
    if offset + 12 < len(data):
      out.write(",")
    out.write("\n")
  out.write("};\n")
  out.write(f"static const size_t {name}_size = {len(data)};\n\n")


def main():
  parser = argparse.ArgumentParser()
  parser.add_argument("--header", required=True)
  parser.add_argument("--source", required=True)
  parser.add_argument("--guard", required=True)
  parser.add_argument("--namespace", default="")
  parser.add_argument("srcs", nargs="+")
  args = parser.parse_args()

  namespace_open = f"namespace {args.namespace} {{ " if args.namespace else ""
  namespace_close = (
      f"}}  // namespace {args.namespace}\n" if args.namespace else ""
  )

  header_path = pathlib.Path(args.header)
  source_path = pathlib.Path(args.source)
  header_name = header_path.name

  with header_path.open("w", newline="\n") as hdr:
    hdr.write(f"#ifndef {args.guard}\n")
    hdr.write(f"#define {args.guard}\n")
    hdr.write("#include <string>\n\n")
    if namespace_open:
      hdr.write(namespace_open + "\n")
    for src in args.srcs:
      hdr.write(f"const std::string& get_{_safe_stem(src)}();\n")
    if namespace_close:
      hdr.write(namespace_close)
    hdr.write(f"#endif  // {args.guard}\n")

  with source_path.open("w", newline="\n") as cc:
    cc.write("#include <cstddef>\n")
    cc.write("#include <string>\n")
    cc.write(f'#include "{header_name}"\n\n')
    if namespace_open:
      cc.write(namespace_open + "\n")
    for src in args.srcs:
      safe_stem = _safe_stem(src)
      var_name = f"{safe_stem}_data"
      _write_byte_array(cc, var_name, pathlib.Path(src).read_bytes())
      cc.write(f"const std::string& get_{safe_stem}() {{\n")
      cc.write("  static const std::string* const kInstance = new std::string(\n")
      cc.write(
          f"      reinterpret_cast<const char*>({var_name}), {var_name}_size);\n"
      )
      cc.write("  return *kInstance;\n")
      cc.write("}\n\n")
    if namespace_close:
      cc.write(namespace_close)


if __name__ == "__main__":
  main()
