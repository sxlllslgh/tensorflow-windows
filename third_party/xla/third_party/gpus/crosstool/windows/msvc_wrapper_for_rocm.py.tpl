#!/usr/bin/env python
"""MSVC-compatible crosstool wrapper for native Windows ROCm builds."""

from argparse import ArgumentParser
import ctypes
import locale
import os
import re
import subprocess
import sys
import tempfile

if hasattr(sys.stdout, "reconfigure"):
  sys.stdout.reconfigure(encoding="utf-8", errors="replace")

CPU_COMPILER = "%{cpu_compiler}"
HIPCC_PATH = "%{hipcc_path}"
ROCM_ROOT = "%{rocm_root}"
CLANG_RESOURCE_DIR = "%{clang_resource_dir}"
ROCM_AMDGPU_TARGETS = [%{rocm_amdgpu_targets}]
VERBOSE = "%{crosstool_verbose}" == "1"


class Error(Exception):
  pass


def Log(value):
  print("gpus/crosstool: {0}".format(value))


def ShortPath(path):
  path = path.replace("/", "\\")
  if not os.path.exists(path):
    return path
  buf = ctypes.create_unicode_buffer(32768)
  res = ctypes.windll.kernel32.GetShortPathNameW(path, buf, len(buf))
  if res == 0:
    return path
  return buf.value


def NormalizePathFlag(value):
  if len(value) >= 2 and value[1] == ":":
    return ShortPath(value)
  return value


def ExpandParamsFileForArgv():
  new_argv = []
  for arg in sys.argv:
    if arg.startswith("@"):
      with open(arg[1:]) as params_file:
        new_argv.extend([line.strip() for line in params_file if line.strip()])
    else:
      new_argv.append(arg)
  sys.argv = new_argv


def GetOptionValue(argv, option):
  parser = ArgumentParser(prefix_chars="-/")
  parser.add_argument(option, nargs="*", action="append")
  option_name = option.lstrip("-/").replace("-", "_")
  args, leftover = parser.parse_known_args(argv)
  if args and vars(args)[option_name]:
    return sum(vars(args)[option_name], []), leftover
  return [], leftover


def ProcessFlagForCommandFile(flag):
  if flag.startswith("/D") or flag.startswith("-D"):
    if flag.endswith('"') and not flag.endswith('\\"'):
      flag = '\\"'.join(flag.split('"', 1))
      flag = '\\"'.join(flag.rsplit('"', 1))
      return flag
  return flag


def FilterMsvcArgs(argv):
  ignored_prefixes = (
      "-Wno-",
      "/Wno-",
      "-Wno-error=",
      "/Wno-error=",
      "-Werror=",
      "/Werror=",
  )
  std_map = {
      "c11": "c11",
      "gnu11": "c11",
      "c17": "c17",
      "gnu17": "c17",
      "c++14": "c++14",
      "gnu++14": "c++14",
      "c++17": "c++17",
      "gnu++17": "c++17",
      "c++20": "c++20",
      "gnu++20": "c++20",
      "c++latest": "c++latest",
  }
  filtered = []
  for arg in argv:
    if arg.startswith(ignored_prefixes):
      continue
    if arg.startswith("-std=") and arg[5:] in std_map:
      mapped_std = std_map[arg[5:]]
      filtered.append("/std:" + mapped_std)
      if mapped_std in ("c11", "c17"):
        filtered.append("/experimental:c11atomics")
      continue
    if arg.startswith("-std:") and arg[5:] in std_map:
      mapped_std = std_map[arg[5:]]
      filtered.append("/std:" + mapped_std)
      if mapped_std in ("c11", "c17"):
        filtered.append("/experimental:c11atomics")
      continue
    filtered.append(arg)
  return filtered


def AddExecrootExternalIncludeFallbacks(argv):
  result = []
  extra_includes = set()
  cwd = os.getcwd()
  include_root_markers = (
      "/google/protobuf/",
      "/absl/",
      "/upb/",
      "/utf8_range/",
  )
  for arg in argv:
    result.append(arg)
    include_path = None
    if arg.startswith("/I") and len(arg) > 2:
      include_path = arg[2:]
    elif arg.startswith("-I") and len(arg) > 2:
      include_path = arg[2:]
    if not include_path:
      continue
    include_path = include_path.replace("\\", "/")
    marker = "/bin/external/"
    if marker not in include_path:
      continue
    external_path = "external/" + include_path.split(marker, 1)[1]
    virtual_index = external_path.find("/_virtual_includes/")
    if virtual_index >= 0:
      external_path = external_path[:virtual_index]
      for root_marker in include_root_markers:
        marker_index = external_path.find(root_marker)
        if marker_index >= 0:
          root_path = external_path[:marker_index]
          if os.path.isdir(os.path.join(cwd, root_path)):
            extra_includes.add(root_path)
    external_path = external_path.rstrip("/")
    if os.path.isdir(os.path.join(cwd, external_path)):
      extra_includes.add(external_path)
  for include_path in sorted(extra_includes):
    result.append("/I" + include_path)
  return result


def WriteMsvcResponseFile(args):
  response_file = tempfile.NamedTemporaryFile(
      mode="w", suffix=".rsp", prefix="msvc_args_", delete=False)
  try:
    response_file.write("\n".join(ProcessFlagForCommandFile(arg) for arg in args))
    response_file.write("\n")
    return "@" + response_file.name
  finally:
    response_file.close()


def WriteResponseFile(args, prefix):
  response_file = tempfile.NamedTemporaryFile(
      mode="w", suffix=".rsp", prefix=prefix, delete=False)
  try:
    response_file.write("\n".join(NormalizeHipResponseArg(arg) for arg in args))
    response_file.write("\n")
    return response_file.name
  finally:
    response_file.close()


def NormalizeHipResponseArg(arg):
  if "\\" not in arg or arg.startswith(("-D", "/D")):
    return arg
  return arg.replace("\\", "/")


def DecodeCompilerOutput(data):
  encodings = [
      locale.getpreferredencoding(False),
      "mbcs",
      sys.getfilesystemencoding(),
      "utf-8",
  ]
  tried = set()
  for encoding in encodings:
    if not encoding or encoding in tried:
      continue
    tried.add(encoding)
    try:
      return data.decode(encoding)
    except (LookupError, UnicodeDecodeError):
      pass
  return data.decode("utf-8", errors="replace")


def NormalizeShowIncludes(output):
  prefixes = (
      "\u6ce8\u610f: \u5305\u542b\u6587\u4ef6:",
      "\u6ce8\u610f: \u5305\u542b\u6587\u4ef6\uff1a",
      "Note: including file:",
  )
  normalized = []
  for line in output.splitlines(True):
    newline = ""
    body = line
    if line.endswith("\r\n"):
      body = line[:-2]
      newline = "\r\n"
    elif line.endswith("\n") or line.endswith("\r"):
      body = line[:-1]
      newline = line[-1]
    stripped = body.lstrip()
    leading = body[:len(body) - len(stripped)]
    for prefix in prefixes:
      if stripped.startswith(prefix):
        body = leading + "Note: including file:" + stripped[len(prefix):]
        break
    normalized.append(body + newline)
  return "".join(normalized)


def RunCompilerCommand(cmd, env=None):
  if env is None:
    env = os.environ.copy()
  env.setdefault("VSLANG", "1033")
  proc = subprocess.Popen(
      cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
  output, _ = proc.communicate()
  if output:
    sys.stdout.write(NormalizeShowIncludes(DecodeCompilerOutput(output)))
    sys.stdout.flush()
  return proc.returncode


def InvokeCpuCompiler(argv):
  argv = AddExecrootExternalIncludeFallbacks(FilterMsvcArgs(argv))
  if os.name == "nt":
    return RunCompilerCommand([CPU_COMPILER, WriteMsvcResponseFile(argv)])
  return RunCompilerCommand([CPU_COMPILER] + argv)


def _parse_output(argv):
  out_file = [arg for arg in argv if arg.startswith("/Fo")]
  if len(out_file) != 1:
    raise Error("Please specify exactly one /Fo output file for ROCm compilation.")
  return out_file[0][3:]


def _source_files(argv):
  src_files = [arg for arg in argv if re.search(r"\.(cpp|cc|c|cxx|C|cu)$", arg)]
  if not src_files:
    raise Error("No source files found for ROCm compilation.")
  return src_files


def _collect_msvc_option(argv, option):
  values, leftover = GetOptionValue(argv, option)
  result = []
  for value in values:
    result.append(value)
  stripped = []
  for arg in leftover:
    if arg.startswith(option) and len(arg) > len(option):
      result.append(arg[len(option):])
    else:
      stripped.append(arg)
  return result, stripped


def InvokeHipcc(argv, log=False):
  src_files = _source_files(argv)
  out_file = _parse_output(argv)

  includes, argv = _collect_msvc_option(argv, "/I")
  defines, argv = _collect_msvc_option(argv, "/D")
  undefines, argv = _collect_msvc_option(argv, "/U")

  archs, argv = GetOptionValue(argv, "--offload-arch")
  if not archs:
    archs = ROCM_AMDGPU_TARGETS

  opt_values, argv = GetOptionValue(argv, "/O")
  opt = ["-O2"] if opt_values and opt_values[0] != "d" else ["-g"]

  hipcc_cmd = [
      ShortPath(HIPCC_PATH),
      "-c",
      "-x",
      "hip",
      "-std=c++17",
      "--rocm-path=%s" % ShortPath(ROCM_ROOT),
      "--rocm-device-lib-path=%s" % ShortPath(os.path.join(ROCM_ROOT, "amdgcn", "bitcode")),
      "-resource-dir=%s" % ShortPath(CLANG_RESOURCE_DIR),
      "-D__HIP_PLATFORM_AMD__",
      "-DEIGEN_USE_HIP",
      "-DTENSORFLOW_USE_ROCM=1",
  ]
  hipcc_cmd += opt
  for arch in archs:
    hipcc_cmd.append("--offload-arch=%s" % arch)
  for include in includes:
    hipcc_cmd.append("-I" + NormalizePathFlag(include))
  for define in defines:
    if "BAZEL_CURRENT_REPOSITORY" not in define:
      hipcc_cmd.append("-D" + define)
  for undefine in undefines:
    hipcc_cmd.append("-U" + undefine)
  hipcc_cmd += ["-o", out_file]
  hipcc_cmd += src_files

  env = os.environ.copy()
  env["HIP_PLATFORM"] = env.get("HIP_PLATFORM", "amd")
  env["HIP_PATH"] = ShortPath(ROCM_ROOT)
  env["ROCM_PATH"] = ShortPath(ROCM_ROOT)

  if log:
    Log(hipcc_cmd)

  if os.name == "nt":
    response_file = WriteResponseFile(hipcc_cmd[1:], "hipcc_args_")
    return RunCompilerCommand([hipcc_cmd[0], "@" + response_file], env=env)
  return RunCompilerCommand(hipcc_cmd, env=env)


def main():
  ExpandParamsFileForArgv()
  parser = ArgumentParser()
  parser.add_argument("-x", nargs=1)
  parser.add_argument("--rocm_log", action="store_true")
  args, leftover = parser.parse_known_args(sys.argv[1:])

  if args.x and args.x[0] == "rocm":
    return InvokeHipcc(leftover, log=args.rocm_log or VERBOSE)

  cpu_compiler_flags = [
      flag for flag in sys.argv[1:]
      if flag != "--rocm_log" and not flag.startswith("--offload-arch")
  ]
  return InvokeCpuCompiler(cpu_compiler_flags)


if __name__ == "__main__":
  sys.exit(main())
