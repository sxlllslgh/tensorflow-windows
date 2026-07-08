"""Filters TensorFlow C++ raw Windows DEF files to a public export set.

This is a maintenance helper for tensorflow_cc.dll. Build the target once with
`--output_groups=def_file`, then run this tool against the generated raw DEF.
The resulting source DEF should stay below the MSVC import-library limit while
exporting symbols that user C and C++ programs are likely to link against.
"""

from __future__ import annotations

import argparse
from pathlib import Path


CORE_TF_MARKERS = (
    "@Scope@tensorflow@@",
    "@ClientSession@tensorflow@@",
    "@Input@tensorflow@@",
    "@Output@tensorflow@@",
    "@Operation@tensorflow@@",
    "@Tensor@tensorflow@@",
    "@TensorShape@tensorflow@@",
    "@TensorShapeRep@tensorflow@@",
    "@?$TensorShapeBase@",
    "@Session@tensorflow@@",
    "@SessionOptions@tensorflow@@",
    "@RunOptions@tensorflow@@",
    "@RunMetadata@tensorflow@@",
    "@Graph@tensorflow@@",
    "@GraphDef@tensorflow@@",
    "@NodeDef@tensorflow@@",
    "@TensorProto@tensorflow@@",
    "@AttrValue@tensorflow@@",
    "@CallableOptions@tensorflow@@",
    "@DeviceAttributes@tensorflow@@",
    "@ConfigProto@tensorflow@@",
    "@FunctionDef@tensorflow@@",
    "@OpDef@tensorflow@@",
    "@MetaGraphDef@tensorflow@@",
    "@SignatureDef@tensorflow@@",
    "@SavedModel@tensorflow@@",
)

CORE_TF_CLASSES = (
    "Scope",
    "ClientSession",
    "Input",
    "Output",
    "Operation",
    "Tensor",
    "TensorShape",
    "TensorShapeRep",
    "PartialTensorShape",
    "Session",
    "SessionOptions",
    "RunOptions",
    "RunMetadata",
    "Graph",
    "GraphDef",
    "NodeDef",
    "TensorProto",
    "AttrValue",
    "CallableOptions",
    "DeviceAttributes",
    "ConfigProto",
    "FunctionDef",
    "OpDef",
    "MetaGraphDef",
    "SignatureDef",
    "SavedModel",
    "SavedModelBundle",
    "SavedModelBundleLite",
)

TF_PUBLIC_FREE_FUNCTION_PREFIXES = (
    "?DataType",
    "?NewSession@tensorflow@@",
    "?ReadBinaryProto@tsl@@",
    "?ReadTextProto@tsl@@",
    "?ReadTextOrBinaryProto@tsl@@",
    "?WriteBinaryProto@tsl@@",
    "?WriteTextProto@tsl@@",
    "?LoadSavedModel@tensorflow@@",
    "?MaybeSavedModelDirectory@tensorflow@@",
    "?ReadBinaryProto@tensorflow@@",
    "?ReadTextProto@tensorflow@@",
    "?WriteBinaryProto@tensorflow@@",
    "?WriteTextProto@tensorflow@@",
)

SAVED_MODEL_MARKERS = (
    "@saved_model@tensorflow@@",
    "@SavedModelBundle@tensorflow@@",
    "@SavedModelBundleLite@tensorflow@@",
)

ABSL_MARKERS = (
    "@Status@lts_",
    "@StatusRep@status_internal@lts_",
    "@status_internal@lts_",
    "@LogMessage@log_internal@lts_",
    "@LogMessageFatal@log_internal@lts_",
    "MakeCheckOpString",
    "@Cord@lts_",
)

PROTOBUF_MARKERS = (
    "@MessageLite@protobuf@google@@",
    "@Message@protobuf@google@@",
    "@Arena@protobuf@google@@",
    "@RepeatedPtrField@protobuf@google@@",
    "@RepeatedField@protobuf@google@@",
)

TF_STRING_MARKERS = (
    "@strings@tensorflow@@",
)


def is_noise(sym: str, is_data: bool) -> bool:
    if sym == "?has_gpu_options@ConfigProto@tensorflow@@QEBA_NXZ":
        return True
    if sym.startswith(("??_R", "??_7", "??_8")):
        return True
    if sym.startswith(("?$S", "?$TSS", "?$TSS0", "?$TSS1", "?$TSS2")):
        return True
    if "<lambda" in sym:
        return True
    if sym.startswith("??$") and "@ops@tensorflow@@" not in sym:
        return True
    if "RTTI" in sym:
        return True
    if is_data:
        return not (
            sym.startswith("?DEVICE_@tensorflow@@")
            or sym.startswith("?tf_")
            or sym.startswith("?TF_")
        )
    return False


def is_tf_public_class_special(sym: str) -> bool:
    for cls in CORE_TF_CLASSES:
        scoped = f"{cls}@tensorflow@@"
        if sym.startswith((f"??0{scoped}", f"??1{scoped}", f"??4{scoped}")):
            return True
    return sym.startswith(
        (
            "??0?$TensorShapeBase@",
            "??1?$TensorShapeBase@",
            "??4?$TensorShapeBase@",
        )
    )


def is_absl_public_class_special(sym: str) -> bool:
    return sym.startswith(
        (
            "??0Status@lts_",
            "??1Status@lts_",
            "??4Status@lts_",
            "??0StatusRep@status_internal@lts_",
            "??1StatusRep@status_internal@lts_",
            "??0LogMessage@log_internal@lts_",
            "??1LogMessage@log_internal@lts_",
            "??0LogMessageFatal@log_internal@lts_",
            "??1LogMessageFatal@log_internal@lts_",
            "??0Cord@lts_",
            "??1Cord@lts_",
            "??4Cord@lts_",
        )
    )


def keep_symbol(sym: str, is_data: bool) -> bool:
    if "MakeCheckOpString" in sym:
        return True
    if is_noise(sym, is_data):
        return False
    if sym.startswith(("TF_", "TFE_", "TSL_")):
        return True
    if sym.startswith(TF_PUBLIC_FREE_FUNCTION_PREFIXES):
        return True
    if "@ops@tensorflow@@" in sym:
        if sym.startswith(("??$_Emplace", "??$_Append", "??$_Insert", "??$_Reallocate")):
            return False
        return True
    if is_tf_public_class_special(sym):
        return True
    if any(marker in sym for marker in CORE_TF_MARKERS):
        return True
    if any(marker in sym for marker in SAVED_MODEL_MARKERS):
        return True
    if any(marker in sym for marker in TF_STRING_MARKERS):
        return True
    if is_absl_public_class_special(sym):
        return True
    if any(marker in sym for marker in ABSL_MARKERS):
        return True
    if any(marker in sym for marker in PROTOBUF_MARKERS):
        return True
    return False


def read_seed_defs(paths: list[str]) -> set[str]:
    seeds: set[str] = set()
    for path in paths:
        with Path(path).open("r", encoding="utf-8", errors="ignore") as src:
            for raw in src:
                line = raw.strip()
                if not line or line == "EXPORTS" or line.startswith("LIBRARY"):
                    continue
                parts = line.split()
                if not parts:
                    continue
                sym = parts[0]
                is_data = "DATA" in parts[1:]
                seeds.add(sym + (" \t DATA" if is_data else ""))
    return seeds


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", required=True, help="raw DEF emitted by Bazel")
    parser.add_argument("--output", required=True, help="filtered DEF to write")
    parser.add_argument("--library", required=True, help="DLL name for the LIBRARY line")
    parser.add_argument(
        "--seed-def",
        action="append",
        default=[],
        help="existing curated DEF whose exact exports must be preserved",
    )
    args = parser.parse_args()

    seed_symbols = read_seed_defs(args.seed_def)
    seen: set[str] = set()
    kept: list[str] = []

    with Path(args.input).open("r", encoding="utf-8", errors="ignore") as src:
        for raw in src:
            line = raw.strip()
            if not line or line == "EXPORTS" or line.startswith("LIBRARY"):
                continue
            parts = line.split()
            if not parts:
                continue
            sym = parts[0]
            is_data = "DATA" in parts[1:]
            normalized = sym + (" \t DATA" if is_data else "")
            if normalized in seed_symbols or keep_symbol(sym, is_data):
                if normalized not in seen:
                    seen.add(normalized)
                    kept.append(normalized)

    out = Path(args.output)
    out.parent.mkdir(parents=True, exist_ok=True)
    with out.open("w", encoding="ascii", newline="\n") as dst:
        dst.write(f"LIBRARY {args.library}\n")
        dst.write("EXPORTS\n")
        for sym in sorted(kept):
            dst.write(f"  {sym}\n")

    print(f"wrote {out} exports={len(kept)}")


if __name__ == "__main__":
    main()
