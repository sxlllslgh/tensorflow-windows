#!/usr/bin/env python
# Copyright 2015 The TensorFlow Authors. All Rights Reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
# ==============================================================================

"""Crosstool wrapper for compiling CUDA programs with nvcc on Windows.

DESCRIPTION:
  This script is the Windows version of //third_party/gpus/crosstool/crosstool_wrapper_is_not_gcc
"""

from argparse import ArgumentParser
import locale
import os
import subprocess
import re
import sys
import tempfile

if hasattr(sys.stdout, 'reconfigure'):
  sys.stdout.reconfigure(encoding='utf-8', errors='replace')

# Template values set by cuda_autoconf.
CPU_COMPILER = ('%{cpu_compiler}')
GCC_HOST_COMPILER_PATH = ('%{gcc_host_compiler_path}')

NVCC_PATH = '%{nvcc_path}'
NVCC_VERSION = '%{cuda_version}'
NVCC_TEMP_DIR = "%{nvcc_tmp_dir}"

def ExpandParamFiles(argv):
  """Expands Bazel @params files into argv entries."""
  expanded = []
  for arg in argv:
    if arg.startswith('@') and os.path.exists(arg[1:]):
      with open(arg[1:], 'r') as params_file:
        for line in params_file:
          line = line.strip()
          if line:
            line = line.replace(r'\"', '"')
            expanded.append(line)
    else:
      expanded.append(arg)
  return expanded

def StripBazelWrapperFlags(argv):
  """Drops clang-style -B wrapper flags before invoking nvcc or cl."""
  stripped = []
  skip_next = False
  for i, arg in enumerate(argv):
    if skip_next:
      skip_next = False
      continue
    if (arg == '-B' and i + 1 < len(argv) and
        'msvc_wrapper_for_nvcc.py' in argv[i + 1].replace('\\', '/')):
      skip_next = True
      continue
    stripped.append(arg)
  return stripped


def FilterMsvcArgs(argv):
  """Drops GCC/Clang warning flags that MSVC rejects."""
  ignored_prefixes = (
      '-Wno-',
      '/Wno-',
      '-Wno-error=',
      '/Wno-error=',
      '-Werror=',
      '/Werror=',
  )
  std_map = {
      'c11': 'c11',
      'gnu11': 'c11',
      'c17': 'c17',
      'gnu17': 'c17',
      'c++14': 'c++14',
      'gnu++14': 'c++14',
      'c++17': 'c++17',
      'gnu++17': 'c++17',
      'c++20': 'c++20',
      'gnu++20': 'c++20',
      'c++latest': 'c++latest',
  }
  filtered = []
  for arg in argv:
    if arg.startswith(ignored_prefixes):
      continue
    if arg.startswith('-std=') and arg[5:] in std_map:
      mapped_std = std_map[arg[5:]]
      filtered.append('/std:' + mapped_std)
      if mapped_std in ('c11', 'c17'):
        filtered.append('/experimental:c11atomics')
      continue
    if arg.startswith('-std:') and arg[5:] in std_map:
      mapped_std = std_map[arg[5:]]
      filtered.append('/std:' + mapped_std)
      if mapped_std in ('c11', 'c17'):
        filtered.append('/experimental:c11atomics')
      continue
    filtered.append(arg)
  return filtered


def Log(s):
  print('gpus/crosstool: {0}'.format(s))


def DecodeCompilerOutput(data):
  """Decodes MSVC output using the local Windows code page when needed."""
  encodings = [
      locale.getpreferredencoding(False),
      'mbcs',
      sys.getfilesystemencoding(),
      'utf-8',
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
  return data.decode('utf-8', errors='replace')


def NormalizeShowIncludes(output):
  """Translates localized MSVC /showIncludes lines for Bazel's parser."""
  prefixes = (
      '注意: 包含文件:',
      '注意: 包含文件：',
      'Note: including file:',
  )
  normalized = []
  for line in output.splitlines(True):
    newline = ''
    body = line
    if line.endswith('\r\n'):
      body = line[:-2]
      newline = '\r\n'
    elif line.endswith('\n') or line.endswith('\r'):
      body = line[:-1]
      newline = line[-1]
    stripped = body.lstrip()
    leading = body[:len(body) - len(stripped)]
    for prefix in prefixes:
      if stripped.startswith(prefix):
        body = leading + 'Note: including file:' + stripped[len(prefix):]
        break
    normalized.append(body + newline)
  return ''.join(normalized)


def WriteMsvcResponseFile(args):
  """Writes MSVC args to a response file and returns the @file argument."""
  response_file = tempfile.NamedTemporaryFile(
      mode='w', suffix='.rsp', prefix='msvc_args_', delete=False)
  try:
    response_file.write('\n'.join(EscapeMsvcResponseArg(arg) for arg in args))
    response_file.write('\n')
    return '@' + response_file.name
  finally:
    response_file.close()


def EscapeMsvcResponseArg(arg):
  """Escapes macro string-literal quotes for MSVC response files."""
  if arg.startswith(('/D', '-D')):
    return arg.replace('"', r'\"')
  return arg


def RunCompilerCommand(cmd, env=None):
  """Runs a compiler and emits Bazel-compatible compiler output."""
  if env is None:
    env = os.environ.copy()
  env.setdefault('VSLANG', '1033')
  proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          env=env)
  output, _ = proc.communicate()
  if output:
    sys.stdout.write(NormalizeShowIncludes(DecodeCompilerOutput(output)))
    sys.stdout.flush()
  return proc.returncode


def GetOptionValue(argv, option):
  """Extract the list of values for option from options.

  Args:
    option: The option whose value to extract.

  Returns:
    1. A list of values, either directly following the option,
    (eg., /opt val1 val2) or values collected from multiple occurrences of
    the option (eg., /opt val1 /opt val2).
    2. The leftover options.
  """

  parser = ArgumentParser(prefix_chars='-/')
  parser.add_argument(option, nargs='*', action='append')
  option = option.lstrip('-/').replace('-', '_')
  args, leftover = parser.parse_known_args(argv)
  if args and vars(args)[option]:
    return (sum(vars(args)[option], []), leftover)
  return ([], leftover)

def _update_options(nvcc_options):
  if NVCC_VERSION in ("7.0",):
    return nvcc_options

  update_options = { "relaxed-constexpr" : "expt-relaxed-constexpr" }
  return [ update_options[opt] if opt in update_options else opt
                    for opt in nvcc_options ]

def GetNvccOptions(argv):
  """Collect the -nvcc_options values from argv.

  Args:
    argv: A list of strings, possibly the argv passed to main().

  Returns:
    1. The string that can be passed directly to nvcc.
    2. The leftover options.
  """

  parser = ArgumentParser()
  parser.add_argument('-nvcc_options', nargs='*', action='append')

  args, leftover = parser.parse_known_args(argv)

  if args.nvcc_options:
    options = _update_options(sum(args.nvcc_options, []))
    return (['--' + a for a in options], leftover)
  return ([], leftover)


def InvokeNvcc(argv, log=False):
  """Call nvcc with arguments assembled from argv.

  Args:
    argv: A list of strings, possibly the argv passed to main().
    log: True if logging is requested.

  Returns:
    The return value of calling os.system('nvcc ' + args)
  """

  src_files = [f for f in argv if
               re.search(r'\.cpp$|\.cc$|\.c$|\.cxx$|\.C$', f)]
  if len(src_files) == 0:
    raise Error('No source files found for cuda compilation.')

  out_file = [ f for f in argv if f.startswith('/Fo') ]
  if len(out_file) != 1:
    raise Error('Please specify exactly one output file for cuda compilation.')
  out = ['-o', out_file[0][len('/Fo'):]]

  nvcc_compiler_options, argv = GetNvccOptions(argv)

  opt_option, argv = GetOptionValue(argv, '/O')
  opt = ['-g']
  if (len(opt_option) > 0 and opt_option[0] != 'd'):
    opt = ['-O2']

  include_options, argv = GetOptionValue(argv, '/I')
  includes = ["-I " + include for include in include_options]

  defines, argv = GetOptionValue(argv, '/D')
  defines = ['-D' + define for define in defines]

  undefines, argv = GetOptionValue(argv, '/U')
  undefines = ['-U' + define for define in undefines]

  fatbin_options, argv = GetOptionValue(argv, '-Xcuda-fatbinary')
  fatbin_options = ['--fatbin-options=' + option for option in fatbin_options]

  m_options = ["-m64"]

  nvccopts = ['-D_FORCE_INLINES']
  compute_capabilities, argv = GetOptionValue(argv, "--cuda-gpu-arch")
  for capability in compute_capabilities:
    capability = capability[len('sm_'):]
    nvccopts += [
        r'-gencode=arch=compute_%s,"code=sm_%s"' % (capability, capability)
    ]
  compute_capabilities, argv = GetOptionValue(argv, '--cuda-include-ptx')
  for capability in compute_capabilities:
    capability = capability[len('sm_'):]
    nvccopts += [
        r'-gencode=arch=compute_%s,"code=compute_%s"' % (capability, capability)
    ]
  _, argv = GetOptionValue(argv, '--no-cuda-include-ptx')

  # The remaining unrecognized options are for the host compiler. Keep this
  # after the CUDA-only option handling above so cl.exe does not see them.
  host_compiler_options = FilterMsvcArgs(
      [option for option in argv if option not in (src_files + out_file)]
  )

  # nvcc doesn't respect the INCLUDE and LIB env vars from MSVC,
  # so we explicity specify the system include paths and library search paths.
  if 'INCLUDE' in os.environ:
    nvccopts += [('--system-include="%s"' % p) for p in os.environ['INCLUDE'].split(";")]
  if 'LIB' in os.environ:
    nvccopts += [('--library-path="%s"' % p) for p in os.environ['LIB'].split(";")]

  nvccopts += nvcc_compiler_options
  nvccopts += undefines
  nvccopts += defines
  nvccopts += m_options
  nvccopts += fatbin_options
  nvccopts += ['--compiler-options=' + ",".join(host_compiler_options)]
  nvccopts += ['-x', 'cu'] + opt + includes + out + ['-c'] + src_files
  # Specify a unique temp directory for nvcc to generate intermediate files,
  # then Bazel can ignore files under NVCC_TEMP_DIR during dependency check
  # http://docs.nvidia.com/cuda/cuda-compiler-driver-nvcc/index.html#options-for-guiding-compiler-driver
  # Different actions are sharing NVCC_TEMP_DIR, so we cannot remove it if the directory already exists.
  if os.path.isfile(NVCC_TEMP_DIR):
    os.remove(NVCC_TEMP_DIR)
  if not os.path.exists(NVCC_TEMP_DIR):
    os.makedirs(NVCC_TEMP_DIR)
  # Provide a unique dir for each compiling action to avoid conflicts.
  tempdir = tempfile.mkdtemp(dir = NVCC_TEMP_DIR)
  nvccopts += ['--keep', '--keep-dir', tempdir]
  # Force C++17 dialect (note, everything in just one string!)
  nvccopts += ['--std c++17']
  if log:
    Log([NVCC_PATH] + nvccopts)

  # Store command line options in a file to avoid hitting the character limit.
  optsfile = tempfile.NamedTemporaryFile(mode='w', dir=tempdir, delete=False)
  optsfile.write("\n".join(nvccopts))
  optsfile.close()

  return RunCompilerCommand([NVCC_PATH, "--options-file", optsfile.name])

def main():
  argv = StripBazelWrapperFlags(ExpandParamFiles(sys.argv[1:]))
  parser = ArgumentParser()
  parser.add_argument('-x', nargs=1)
  parser.add_argument('--cuda_log', action='store_true')
  args, leftover = parser.parse_known_args(argv)

  if args.x and args.x[0] == 'cuda':
    if args.cuda_log: Log('-x cuda')
    if args.cuda_log: Log('using nvcc')
    return InvokeNvcc(leftover, log=args.cuda_log)

  # Strip our flags before passing through to the CPU compiler for files which
  # are not -x cuda. We can't just pass 'leftover' because it also strips -x.
  # We not only want to pass -x to the CPU compiler, but also keep it in its
  # relative location in the argv list (the compiler is actually sensitive to
  # this).
  cpu_compiler_flags = [flag for flag in argv
                             if not flag.startswith(('--cuda_log'))
                             and not flag.startswith(('-nvcc_options'))]

  # Keep the CreateProcess command line short on Windows. Bazel passes most
  # compile actions through @params already, but we expand them above to filter
  # flags that cl.exe rejects.
  cpu_compiler_flags = FilterMsvcArgs(cpu_compiler_flags)
  if os.name == 'nt':
    cpu_compiler_flags = [WriteMsvcResponseFile(cpu_compiler_flags)]
  return RunCompilerCommand([CPU_COMPILER] + cpu_compiler_flags)

if __name__ == '__main__':
  sys.exit(main())
