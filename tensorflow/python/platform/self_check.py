# Copyright 2017 The TensorFlow Authors. All Rights Reserved.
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

"""Platform-specific code for checking the integrity of the TensorFlow build."""
import ctypes
import os
import glob

MSVCP_DLL_NAMES = "msvcp_dll_names"
_DLL_DIRECTORY_HANDLES = []

try:
  from tensorflow.python.platform import build_info
except ImportError:
  raise ImportError("Could not import tensorflow. Do not import tensorflow "
                    "from its source directory; change directory to outside "
                    "the TensorFlow source tree, and relaunch your Python "
                    "interpreter from there.")


def _add_windows_dll_directory(path, seen):
  if not path or path in seen or not os.path.isdir(path):
    return
  add_dll_directory = getattr(os, "add_dll_directory", None)
  if add_dll_directory is None:
    os.environ["PATH"] = path + os.pathsep + os.environ.get("PATH", "")
    seen.add(path)
    return
  _DLL_DIRECTORY_HANDLES.append(add_dll_directory(path))
  seen.add(path)


def _preload_windows_cuda_dll_directories():
  """Registers common CUDA/cuDNN DLL directories for Python 3.8+."""
  seen = set()
  configured = os.environ.get("TF_CUDA_DLL_DIRECTORIES")
  if configured:
    for path in configured.split(os.pathsep):
      _add_windows_dll_directory(path, seen)

  cuda_roots = [
      os.environ.get("CUDA_PATH"),
      os.environ.get("LOCAL_CUDA_PATH"),
      "D:\\CUDA",
  ]
  cudnn_roots = [
      os.environ.get("CUDNN_PATH"),
      os.environ.get("LOCAL_CUDNN_PATH"),
      "D:\\CUDNN",
  ]
  for root in cuda_roots:
    if not root:
      continue
    for path in (
        os.path.join(root, "bin"),
        os.path.join(root, "bin", "x64"),
        os.path.join(root, "extras", "CUPTI", "lib64"),
    ):
      _add_windows_dll_directory(path, seen)
  for root in cudnn_roots:
    if not root:
      continue
    for path in [os.path.join(root, "bin")]:
      _add_windows_dll_directory(path, seen)
    for path in glob.glob(os.path.join(root, "bin", "*", "x64")):
      _add_windows_dll_directory(path, seen)


def preload_check():
  """Raises an exception if the environment is not correctly configured.

  Raises:
    ImportError: If the check detects that the environment is not correctly
      configured, and attempting to load the TensorFlow runtime will fail.
  """
  if os.name == "nt":
    _preload_windows_cuda_dll_directories()
    # Attempt to load any DLLs that the Python extension depends on before
    # we load the Python extension, so that we can raise an actionable error
    # message if they are not found.
    if MSVCP_DLL_NAMES in build_info.build_info:
      missing = []
      for dll_name in build_info.build_info[MSVCP_DLL_NAMES].split(","):
        try:
          ctypes.WinDLL(dll_name)
        except OSError:
          missing.append(dll_name)
      if missing:
        raise ImportError(
            "Could not find the DLL(s) %r. TensorFlow requires that these DLLs "
            "be installed in a directory that is named in your %%PATH%% "
            "environment variable. You may install these DLLs by downloading "
            '"Microsoft C++ Redistributable for Visual Studio 2015, 2017 and '
            '2019" for your platform from this URL: '
            "https://support.microsoft.com/help/2977003/the-latest-supported-visual-c-downloads"
            % " or ".join(missing))
  else:
    # Load a library that performs CPU feature guard checking.  Doing this here
    # as a preload check makes it more likely that we detect any CPU feature
    # incompatibilities before we trigger them (which would typically result in
    # SIGILL).
    from tensorflow.python.platform import _pywrap_cpu_feature_guard
    _pywrap_cpu_feature_guard.InfoAboutUnusedCPUFeatures()
