"""Rules for assembling public TensorFlow headers."""

_INSTALL_HEADERS_SCRIPT = r"""
import os
import shutil
import stat
import sys
from pathlib import Path

out = Path(sys.argv[1])
src_list = Path(sys.argv[2])
system_libs = os.environ.get("TF_SYSTEM_LIBS", "")


def remove_tree(path):
    def onerror(func, target, exc_info):
        os.chmod(target, stat.S_IWRITE)
        func(target)

    if path.exists():
        shutil.rmtree(path, onerror=onerror)


def strip_generated_prefix(directory):
    parts = directory.split("/")
    if len(parts) >= 4 and parts[0] == "bazel-out" and parts[2] in ("genfiles", "bin"):
        return "/".join(parts[3:])
    return directory


def remove_through(value, marker):
    index = value.find(marker)
    if index != -1:
        return value[index + len(marker):]
    return value


def destination_dir(src):
    directory = src.rsplit("/", 1)[0] if "/" in src else ""
    directory = strip_generated_prefix(directory)

    if "local_config_" in directory:
        return None

    if "external/" in directory:
        after_external = directory.split("external/", 1)[1]
        extname = after_external.split("/", 1)[0]
        if extname and extname in system_libs:
            return None

        directory = remove_through(directory, "external/farmhash_archive/src")
        directory = remove_through(directory, "external/" + extname + "/")

        if extname == "com_google_protobuf" and directory.startswith("src/"):
            directory = directory[len("src/"):]

        virtual_markers = ("/_virtual_includes/", "/_virtual_imports/")
        for marker in virtual_markers:
            if marker in directory:
                prefix, rest = directory.split(marker, 1)
                pieces = rest.split("/", 1)
                directory = pieces[1] if len(pieces) > 1 else prefix
                break

        if directory.startswith("_virtual_includes/") or directory.startswith("_virtual_imports/"):
            pieces = directory.split("/", 2)
            directory = pieces[2] if len(pieces) > 2 else ""

    return directory.lstrip("/")


remove_tree(out)
out.mkdir(parents=True, exist_ok=True)

for src in src_list.read_text().splitlines():
    src = src.strip()
    if not src:
        continue

    directory = destination_dir(src)
    if directory is None:
        continue

    dst_dir = out / Path(directory)
    dst_dir.mkdir(parents=True, exist_ok=True)
    dst = dst_dir / Path(src).name
    if dst.exists():
        try:
            dst.chmod(stat.S_IWRITE)
        except OSError:
            pass
    shutil.copyfile(src, dst)
"""


def _tf_install_headers_impl(ctx):
    out_dir = ctx.actions.declare_directory(ctx.attr.out)
    manifest = ctx.actions.declare_file(ctx.label.name + ".srcs")
    script = ctx.actions.declare_file(ctx.label.name + "_installer.py")

    ctx.actions.write(
        output = manifest,
        content = "\n".join([src.path for src in ctx.files.srcs]) + "\n",
    )
    ctx.actions.write(
        output = script,
        content = _INSTALL_HEADERS_SCRIPT,
    )
    ctx.actions.run_shell(
        inputs = ctx.files.srcs + [manifest, script],
        outputs = [out_dir],
        command = "\"C:/Python314/python.exe\" \"%s\" \"%s\" \"%s\"" % (
            script.path,
            out_dir.path,
            manifest.path,
        ),
        mnemonic = "InstallTensorFlowHeaders",
        progress_message = "Installing TensorFlow headers",
        use_default_shell_env = True,
    )

    return [DefaultInfo(files = depset([out_dir]))]


tf_install_headers = rule(
    implementation = _tf_install_headers_impl,
    attrs = {
        "out": attr.string(default = "include"),
        "srcs": attr.label_list(allow_files = True),
    },
)
