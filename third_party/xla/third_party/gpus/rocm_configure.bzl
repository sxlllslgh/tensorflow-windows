"""Repository rule for ROCm autoconfiguration.

`rocm_configure` depends on the following environment variables:

  * `TF_NEED_ROCM`: Whether to enable building with ROCm.
  * `TF_ROCM_CLANG`: Whether to use clang for C++ and HIPCC for ROCm compilation.
  * `TF_SYSROOT`: The sysroot to use when compiling.
  * `CLANG_COMPILER_PATH`: The clang compiler path that will be used for
    host code compilation if TF_ROCM_CLANG is 1.
  * `ROCM_PATH`: The path to the ROCm toolkit. Default is `/opt/rocm`.
  * `TF_ROCM_AMDGPU_TARGETS`: The AMDGPU targets.
  * `TF_ROCM_RBE_DOCKER_IMAGE`: Docker image to be used in rbe worker to execute the action
  * `TF_ROCM_RBE_SINGLE_GPU_POOL`: The name of the rbe pool used to execute single gpu tests
  * `TF_ROCM_RBE_MULTI_GPU_POOL`: The name of the rbe pool used to execute multi gpu tests
"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load(
    "@bazel_tools//tools/cpp:lib_cc_configure.bzl",
    "escape_string",
    "get_env_var",
)
load(
    "@bazel_tools//tools/cpp:windows_cc_configure.bzl",
    "find_msvc_tool",
    "find_vc_path",
    "setup_vc_env_vars",
)
load(
    "//third_party/gpus/rocm:rocm_redist.bzl",
    "create_rocm_distro",
    "rocm_redist",
)
load(
    "//third_party/remote_config:common.bzl",
    "config_repo_label",
    "err_out",
    "execute",
    "files_exist",
    "get_bash_bin",
    "get_cpu_value",
    "get_host_environ",
    "get_python_bin",
    "is_windows",
    "realpath",
    "relative_to",
    "which",
)
load(
    ":compiler_common_tools.bzl",
    "get_cxx_inc_directories",
    "to_list_of_strings",
)
load(
    ":cuda_configure.bzl",
    "enable_cuda",
)
load(
    ":sycl_configure.bzl",
    "enable_sycl",
)

_CLANG_COMPILER_PATH = "CLANG_COMPILER_PATH"
_TF_SYSROOT = "TF_SYSROOT"
_ROCM_TOOLKIT_PATH = "ROCM_PATH"
_TF_ROCM_AMDGPU_TARGETS = "TF_ROCM_AMDGPU_TARGETS"
_TF_ROCM_CONFIG_REPO = "TF_ROCM_CONFIG_REPO"
_DISTRIBUTION_PATH = "rocm/rocm_dist"
_ROCM_DISTRO_VERSION = "ROCM_DISTRO_VERSION"
_ROCM_DISTRO_URL = "ROCM_DISTRO_URL"
_ROCM_DISTRO_HASH = "ROCM_DISTRO_HASH"
_ROCM_DISTRO_LINKS = "ROCM_DISTRO_LINKS"
_TMPDIR = "TMPDIR"

_DEFAULT_ROCM_TOOLKIT_PATH = "/opt/rocm"
_DEFAULT_WINDOWS_ROCM_TOOLKIT_PATH = "C:/Program Files/AMD/ROCm/7.1"
_TF_ROCM_MULTIPLE_PATHS = "TF_ROCM_MULTIPLE_PATHS"
_TF_ROCM_RBE_DOCKER_IMAGE = "TF_ROCM_RBE_DOCKER_IMAGE"
_TF_ROCM_RBE_SINGLE_GPU_POOL = "TF_ROCM_RBE_SINGLE_GPU_POOL"
_TF_ROCM_RBE_MULTI_GPU_POOL = "TF_ROCM_RBE_MULTI_GPU_POOL"
_DEFAULT_TF_ROCM_RBE_SINGLE_GPU_POOL = "linux_x64_gpu"
_DEFAULT_TF_ROCM_RBE_MULTI_GPU_POOL = "linux_x64_multigpu"

# rocm/tensorflow-build:latest-jammy-python3.11-rocm7.0.2
_DEFAULT_TF_ROCM_RBE_DOCKER_IMAGE = "rocm/tensorflow-build@sha256:a2672ff2510b369b4a5f034272a518dc93c2e492894e3befaeef19649632ccaa"
_LLVM_PATH = "LLVM_PATH"

def verify_build_defines(params):
    """Verify all variables that crosstool/BUILD.rocm.tpl expects are substituted.

    Args:
      params: dict of variables that will be passed to the BUILD.tpl template.
    """
    missing = []
    for param in [
        "cxx_builtin_include_directories",
        "extra_no_canonical_prefixes_flags",
        "host_compiler_path",
        "host_compiler_prefix",
        "linker_bin_path",
        "unfiltered_compile_flags",
    ]:
        if ("%{" + param + "}") not in params:
            missing.append(param)

    if missing:
        auto_configure_fail(
            "BUILD.rocm.tpl template is missing these variables: " +
            str(missing) +
            ".\nWe only got: " +
            str(params) +
            ".",
        )

def _get_rocm_tmp_dir_for_windows(repository_ctx):
    escaped_tmp_dir = escape_string(
        get_env_var(repository_ctx, "TMP", "C:\\Windows\\Temp").replace(
            "\\",
            "\\\\",
        ),
    )
    return escaped_tmp_dir + "\\\\rocm_inter_files_tmp_dir"

def _get_msvc_compiler(repository_ctx):
    vc_path = find_vc_path(repository_ctx)
    if not vc_path:
        auto_configure_fail(
            "Visual C++ build tools were not found. Install Visual Studio Build Tools.",
        )
    return find_msvc_tool(repository_ctx, vc_path, "cl.exe").replace("\\", "/")

def _get_win_rocm_defines(repository_ctx, rocm_config):
    if not is_windows(repository_ctx):
        return {
            "%{msvc_env_tmp}": "msvc_not_used",
            "%{msvc_env_path}": "msvc_not_used",
            "%{msvc_env_include}": "msvc_not_used",
            "%{msvc_env_lib}": "msvc_not_used",
            "%{msvc_ml_path}": "msvc_not_used",
            "%{msvc_link_path}": "msvc_not_used",
            "%{msvc_lib_path}": "msvc_not_used",
            "%{cxx_builtin_include_directories}": "[]",
        }

    vc_path = find_vc_path(repository_ctx)
    if not vc_path:
        auto_configure_fail(
            "Visual C++ build tools were not found. Install Visual Studio Build Tools.",
        )

    env = setup_vc_env_vars(repository_ctx, vc_path)
    escaped_paths = escape_string(env["PATH"])
    escaped_include_paths = escape_string(env["INCLUDE"])
    escaped_lib_paths = escape_string(env["LIB"])
    escaped_tmp_dir = escape_string(
        get_env_var(repository_ctx, "TMP", "C:\\Windows\\Temp").replace(
            "\\",
            "\\\\",
        ),
    )

    include_dirs = [_get_rocm_tmp_dir_for_windows(repository_ctx)]
    for path in escaped_include_paths.split(";"):
        if path:
            include_dirs.append(path)
    include_dirs.append(_norm_path(rocm_config.rocm_toolkit_path) + "/include")

    return {
        "%{msvc_env_tmp}": escaped_tmp_dir,
        "%{msvc_env_path}": escaped_paths,
        "%{msvc_env_include}": escaped_include_paths,
        "%{msvc_env_lib}": escaped_lib_paths,
        "%{msvc_ml_path}": find_msvc_tool(repository_ctx, vc_path, "ml64.exe").replace("\\", "/"),
        "%{msvc_link_path}": find_msvc_tool(repository_ctx, vc_path, "link.exe").replace("\\", "/"),
        "%{msvc_lib_path}": find_msvc_tool(repository_ctx, vc_path, "lib.exe").replace("\\", "/"),
        "%{cxx_builtin_include_directories}": to_list_of_strings(include_dirs),
    }

def _patch_windows_clang_resource_dir(repository_ctx, rocm_config):
    resource_dir = "rocm/clang_resource"
    rocm_resource_dir = repository_ctx.path("%s/lib/clang/21" % rocm_config.rocm_toolkit_path)
    repository_ctx.symlink(rocm_resource_dir.get_child("lib"), "%s/lib" % resource_dir)
    rocm_include_dir = rocm_resource_dir.get_child("include")
    for entry in rocm_include_dir.readdir():
        entry_name = entry.basename
        if entry_name == "cuda_wrappers":
            continue
        repository_ctx.symlink(entry, "%s/include/%s" % (resource_dir, entry_name))
    cuda_wrappers_dir = rocm_include_dir.get_child("cuda_wrappers")
    for entry in cuda_wrappers_dir.readdir():
        entry_name = entry.basename
        if entry_name == "cmath":
            continue
        repository_ctx.symlink(entry, "%s/include/cuda_wrappers/%s" % (resource_dir, entry_name))

    msvc_cmath = None
    for include_path in _get_win_rocm_defines(repository_ctx, rocm_config)["%{msvc_env_include}"].split(";"):
        candidate = repository_ctx.path(include_path).get_child("cmath")
        if candidate.exists:
            msvc_cmath = candidate
            break
    if msvc_cmath == None:
        auto_configure_fail("Could not find MSVC cmath while configuring Windows ROCm.")

    cmath_text = repository_ctx.read(msvc_cmath)
    cmath_text = cmath_text.replace("\r\n", "\n")
    start_marker = "#ifdef __clang__\n// Clang provides efficient builtins"
    end_marker = "#endif // ^^^ defined(__clang__) ^^^"
    start = cmath_text.find(start_marker)
    end = cmath_text.find(end_marker, start)
    if start < 0 or end < 0:
        auto_configure_fail("MSVC cmath layout did not match the Windows ROCm compatibility patch.")
    end = end + len(end_marker)
    patched_cmath_text = (
        cmath_text[:start] +
        "// TensorFlow native Windows ROCm: HIP provides device cmath overloads.\n" +
        cmath_text[end:]
    )
    repository_ctx.file("%s/include/cuda_wrappers/cmath" % resource_dir, patched_cmath_text)
    return resource_dir

def find_cc(repository_ctx):
    """Find the C++ compiler."""

    target_cc_name = "clang"
    cc_name = target_cc_name

    cc_name_from_env = get_host_environ(repository_ctx, _CLANG_COMPILER_PATH)
    if cc_name_from_env:
        cc_name = cc_name_from_env
    if cc_name.startswith("/"):
        # Absolute path, maybe we should make this supported by our which function.
        return cc_name
    cc = which(repository_ctx, cc_name)
    if cc == None:
        fail(("Cannot find {}, either correct your path or set the {}" +
              " environment variable").format(target_cc_name, _CLANG_COMPILER_PATH))
    return cc

def auto_configure_fail(msg):
    """Output failure message when rocm configuration fails."""
    red = "\033[0;31m"
    no_color = "\033[0m"
    fail("\n%sROCm Configuration Error:%s %s\n" % (red, no_color, msg))

def auto_configure_warning(msg):
    """Output warning message during auto configuration."""
    yellow = "\033[1;33m"
    no_color = "\033[0m"
    print("\n%sAuto-Configuration Warning:%s %s\n" % (yellow, no_color, msg))

# END cc_configure common functions (see TODO above).

def _rocm_include_path(repository_ctx, rocm_config, bash_bin):
    """Generates the entries for rocm inc dirs based on rocm_config.

    Args:
      repository_ctx: The repository context.
      rocm_config: The path to the gcc host compiler.
      bash_bin: path to the bash interpreter.

    Returns:
      A string containing the Starlark string for each of the hipcc
      compiler include directories, which can be added to the CROSSTOOL
      file.
    """
    inc_dirs = []

    # Add HIP-Clang headers (relative to rocm root)
    rocm_path = repository_ctx.path(rocm_config.rocm_toolkit_path)
    if is_windows(repository_ctx):
        clang_path = rocm_path.get_child("bin/clang.exe")
        resource_dir_result = execute(repository_ctx, [str(clang_path), "-print-resource-dir"])

        if resource_dir_result.return_code:
            auto_configure_fail("Failed to run ROCm clang -print-resource-dir: %s" % err_out(resource_dir_result))

        resource_dir = resource_dir_result.stdout.strip().replace("\\", "/")
        inc_dirs.append(resource_dir + "/include")
        inc_dirs.append(resource_dir + "/share")
        inc_dirs.append(_norm_path(rocm_config.rocm_toolkit_path) + "/include")
        return inc_dirs

    clang_path = rocm_path.get_child("llvm/bin/clang")
    resource_dir_result = execute(repository_ctx, [str(clang_path), "-print-resource-dir"])

    if resource_dir_result.return_code:
        auto_configure_fail("Failed to run hipcc -print-resource-dir: %s" % err_out(resource_dir_result))

    resource_dir_abs = resource_dir_result.stdout.strip()

    resource_dir_rel = relative_to(repository_ctx, str(rocm_path.realpath), resource_dir_abs, bash_bin)

    resource_dir = str(rocm_path.get_child(resource_dir_rel))

    inc_dirs.append(resource_dir + "/include")
    inc_dirs.append(resource_dir + "/share")

    return inc_dirs

def _enable_rocm(repository_ctx):
    enable_rocm = get_host_environ(repository_ctx, "TF_NEED_ROCM")
    if enable_rocm == "1":
        if get_cpu_value(repository_ctx) != "Linux":
            auto_configure_warning("Using experimental native Windows ROCm configure")
        return True
    return False

def _amdgpu_targets(repository_ctx, rocm_toolkit_path, bash_bin):
    """Returns a list of strings representing AMDGPU targets."""
    amdgpu_targets_str = get_host_environ(repository_ctx, _TF_ROCM_AMDGPU_TARGETS)
    if not amdgpu_targets_str:
        if is_windows(repository_ctx):
            arch_tool = repository_ctx.path("%s/bin/amdgpu-arch.exe" % rocm_toolkit_path)
            result = execute(repository_ctx, [str(arch_tool)], allow_failure = True)
        else:
            cmd = "%s/bin/rocm_agent_enumerator" % rocm_toolkit_path
            result = execute(repository_ctx, [bash_bin, "-c", cmd], allow_failure = True)
        targets = [target for target in result.stdout.strip().split("\n") if target and target != "gfx000"]
        targets = {x: None for x in targets}
        targets = list(targets.keys())
        amdgpu_targets_str = ",".join(targets)
    if not amdgpu_targets_str and is_windows(repository_ctx):
        auto_configure_warning("TF_ROCM_AMDGPU_TARGETS is not set and amdgpu-arch returned no target; defaulting to gfx1100")
        amdgpu_targets_str = "gfx1100"
    amdgpu_targets = [amdgpu for amdgpu in amdgpu_targets_str.split(",") if amdgpu]
    for amdgpu_target in amdgpu_targets:
        if amdgpu_target[:3] != "gfx":
            auto_configure_fail("Invalid AMDGPU target: %s" % amdgpu_target)
    return amdgpu_targets

def _hipcc_env(repository_ctx):
    """Returns the environment variable string for hipcc.

    Args:
        repository_ctx: The repository context.

    Returns:
        A string containing environment variables for hipcc.
    """
    hipcc_env = ""
    for name in [
        "HIP_CLANG_PATH",
        "DEVICE_LIB_PATH",
        "HIP_VDI_HOME",
        "HIPCC_VERBOSE",
        "HIPCC_COMPILE_FLAGS_APPEND",
        "HIPPCC_LINK_FLAGS_APPEND",
        "HCC_AMDGPU_TARGET",
        "HIP_PLATFORM",
    ]:
        env_value = get_host_environ(repository_ctx, name)
        if env_value:
            hipcc_env = (hipcc_env + " " + name + "=\"" + env_value + "\";")
    return hipcc_env.strip()

def _crosstool_verbose(repository_ctx):
    """Returns the environment variable value CROSSTOOL_VERBOSE.

    Args:
        repository_ctx: The repository context.

    Returns:
        A string containing value of environment variable CROSSTOOL_VERBOSE.
    """
    return get_host_environ(repository_ctx, "CROSSTOOL_VERBOSE", "0")

def _lib_name(lib, version = "", static = False):
    """Constructs the name of a library on Linux.

    Args:
      lib: The name of the library, such as "hip"
      version: The version of the library.
      static: True the library is static or False if it is a shared object.

    Returns:
      The platform-specific name of the library.
    """
    if static:
        return "lib%s.a" % lib
    else:
        if version:
            version = ".%s" % version
        return "lib%s.so%s" % (lib, version)

def _rocm_lib_paths(repository_ctx, lib, basedir):
    file_name = _lib_name(lib, version = "", static = False)
    return [
        repository_ctx.path("%s/lib64/%s" % (basedir, file_name)),
        repository_ctx.path("%s/lib64/stubs/%s" % (basedir, file_name)),
        repository_ctx.path("%s/lib/x86_64-linux-gnu/%s" % (basedir, file_name)),
        repository_ctx.path("%s/lib/%s" % (basedir, file_name)),
        repository_ctx.path("%s/lib/%s.0" % (basedir, file_name)),  # hipblaslt has this pattern
        repository_ctx.path("%s/%s" % (basedir, file_name)),
    ]

def _windows_rocm_lib_names(lib):
    names = {
        "amdhip64": ["amdhip64.lib"],
        "amd_comgr": ["amd_comgr_3.lib", "amd_comgr0701.lib"],
        "hipblas": ["libhipblas.dll.a", "hipblas.lib"],
        "hipblaslt": ["libhipblaslt.dll.a", "hipblaslt.lib"],
        "hipfft": ["hipfft.lib"],
        "hiprand": ["hiprand.lib"],
        "hiprtc": ["hiprtc.lib"],
        "hiprtc-builtins": ["hiprtc-builtins.lib"],
        "hipsolver": ["hipsolver.lib"],
        "hipsparse": ["hipsparse.lib"],
        "MIOpen": ["MIOpen.lib"],
        "rccl": ["rccl.lib"],
        "rocblas": ["rocblas.lib"],
        "rocfft": ["rocfft.lib"],
        "rocprofiler-sdk": ["rocprofiler-sdk.lib"],
        "rocprofiler-register": ["rocprofiler-register.lib"],
        "rocrand": ["rocrand.lib"],
        "rocsolver": ["rocsolver.lib"],
        "rocsparse": ["rocsparse.lib"],
        "roctracer64": ["roctracer64.lib"],
    }.get(lib, [lib + ".lib"])
    return names

def _windows_rocm_lib_paths(repository_ctx, lib, basedir):
    result = []
    for name in _windows_rocm_lib_names(lib):
        result.append(repository_ctx.path("%s/lib/%s" % (basedir, name)))
        result.append(repository_ctx.path("%s/bin/%s" % (basedir, name)))
    return result

def _batch_files_exist(repository_ctx, libs_paths, bash_bin):
    all_paths = []
    for row in libs_paths:
        lib_paths = row[1]
        for lib_path in lib_paths:
            all_paths.append(lib_path)
    return files_exist(repository_ctx, all_paths, bash_bin)

def _soversion(repository_ctx, path, bash_bin = None):
    """Returns the soversion of a given library.

    Args:
      repository_ctx: the repository_ctx
      path: a path on the file system
      bash_bin: path to the bash interpreter

    Returns:
      Parsed soversion string form the SONAME dtag of the library
    """
    if bash_bin == None:
        bash_bin = get_bash_bin(repository_ctx)

    exec_result = execute(repository_ctx, [bash_bin, "-c", "readelf --dynamic \"%s\"" % path])

    if exec_result.return_code:
        auto_configure_fail("Failed to run readelf to find soversion: %s" % err_out(exec_result))

    soversion = ""
    for row in exec_result.stdout.strip().split("\n"):
        match = row.find("SONAME")
        if match >= 0:
            match = row.find(".so.", match)
            if match >= 0:
                soversion = row[match + 4:-1]
                break
    return soversion

def _select_rocm_lib_paths(repository_ctx, libs_paths, bash_bin):
    if is_windows(repository_ctx):
        test_results = []
        for row in libs_paths:
            for lib_path in row[1]:
                test_results.append(lib_path.exists)
    else:
        test_results = _batch_files_exist(repository_ctx, libs_paths, bash_bin)

    libs = {}
    i = 0
    for row in libs_paths:
        name = row[0]
        lib_paths = row[1]
        optional = (len(row) > 2 and row[2] == True)
        selected_path = None
        for path in lib_paths:
            if test_results[i] and selected_path == None:
                # For each lib select the first path that exists.
                selected_path = path
            i = i + 1
        if selected_path == None:
            if optional:
                libs[name] = None
                continue
            else:
                auto_configure_fail("Cannot find rocm library %s" % name)

        libs[name] = struct(
            file_name = selected_path.basename,
            path = str(selected_path).replace("\\", "/") if is_windows(repository_ctx) else realpath(repository_ctx, selected_path, bash_bin),
            soversion = "" if is_windows(repository_ctx) else _soversion(repository_ctx, selected_path, bash_bin),
        )

    return libs

def _find_libs(repository_ctx, rocm_config, bash_bin):
    """Returns the ROCm libraries on the system.

    Args:
      repository_ctx: The repository context.
      rocm_config: The ROCm config as returned by _get_rocm_config
      bash_bin: the path to the bash interpreter

    Returns:
      Map of library names to structs of filename and path
    """
    repo_path = str(repository_ctx.path(rocm_config.rocm_toolkit_path))
    if is_windows(repository_ctx):
        required = [
            "amdhip64",
            "rocblas",
            "hiprand",
            "hipsparse",
            "hipsolver",
            "hipfft",
            "rocrand",
            "hipblas",
            "hipblaslt",
        ]
        optional = [
            "MIOpen",
            "rccl",
            "roctracer64",
            "rocsolver",
            "rocprofiler-sdk",
            "amd_comgr",
            "rocfft",
            "rocsparse",
        ]
        libs_paths = (
            [(name, _windows_rocm_lib_paths(repository_ctx, name, repo_path)) for name in required] +
            [(name, _windows_rocm_lib_paths(repository_ctx, name, repo_path), True) for name in optional]
        )
        return _select_rocm_lib_paths(repository_ctx, libs_paths, bash_bin)

    libs_paths = [
        (name, _rocm_lib_paths(repository_ctx, name, path))
        for name, path in [
            ("amdhip64", repo_path),
            ("rocblas", repo_path),
            ("hiprand", repo_path),
            ("MIOpen", repo_path),
            ("rccl", repo_path),
            ("hipsparse", repo_path),
            ("roctracer64", repo_path),
            ("rocsolver", repo_path),
            ("rocsolver", repo_path),
            ("hipsolver", repo_path),
            ("hipfft", repo_path),
            ("rocrand", repo_path),
            ("hipblas", repo_path),
            ("hipblaslt", repo_path),
            ("rocprofiler-sdk", repo_path),
        ]
    ]

    return _select_rocm_lib_paths(repository_ctx, libs_paths, bash_bin)

def find_rocm_config(repository_ctx, rocm_path):
    """Returns ROCm config dictionary from running find_rocm_config.py"""
    python_bin = get_python_bin(repository_ctx)
    exec_result = execute(repository_ctx, [python_bin, repository_ctx.attr._find_rocm_config], env_vars = {"ROCM_PATH": rocm_path})
    if exec_result.return_code:
        auto_configure_fail("Failed to run find_rocm_config.py: %s" % err_out(exec_result))

    # Parse the dict from stdout.
    return dict([tuple(x.split(": ")) for x in exec_result.stdout.splitlines()])

def _get_rocm_config(repository_ctx, bash_bin, rocm_path, install_path):
    """Detects and returns information about the ROCm installation on the system.

    Args:
      repository_ctx: The repository context.
      bash_bin: the path to the path interpreter

    Returns:
      A struct containing the following fields:
        rocm_toolkit_path: The ROCm toolkit installation directory.
        amdgpu_targets: A list of the system's AMDGPU targets.
        rocm_version_number: The version of ROCm on the system.
        miopen_version_number: The version of MIOpen on the system.
        hipruntime_version_number: The version of HIP Runtime on the system.
    """
    config = find_rocm_config(repository_ctx, rocm_path)
    rocm_toolkit_path = config["rocm_toolkit_path"]
    rocm_version_number = config["rocm_version_number"]
    miopen_version_number = config["miopen_version_number"]
    hipruntime_version_number = config["hipruntime_version_number"]
    return struct(
        amdgpu_targets = _amdgpu_targets(repository_ctx, rocm_toolkit_path, bash_bin),
        rocm_toolkit_path = rocm_toolkit_path,
        rocm_version_number = rocm_version_number,
        miopen_version_number = miopen_version_number,
        hipruntime_version_number = hipruntime_version_number,
        install_path = install_path,
    )

def _tpl_path(repository_ctx, labelname):
    return repository_ctx.path(Label("//third_party/gpus/%s.tpl" % labelname))

def _tpl(repository_ctx, tpl, substitutions = {}, out = None):
    if not out:
        out = tpl.replace(":", "/")
    repository_ctx.template(
        out,
        _tpl_path(repository_ctx, tpl),
        substitutions,
    )

_DUMMY_CROSSTOOL_BZL_FILE = """
def error_gpu_disabled():
  fail("ERROR: Building with --config=rocm but TensorFlow is not configured " +
       "to build with GPU support. Please re-run ./configure and enter 'Y' " +
       "at the prompt to build with GPU support.")

  native.genrule(
      name = "error_gen_crosstool",
      outs = ["CROSSTOOL"],
      cmd = "echo 'Should not be run.' && exit 1",
  )

  native.filegroup(
      name = "crosstool",
      srcs = [":CROSSTOOL"],
      output_licenses = ["unencumbered"],
  )
"""

_DUMMY_CROSSTOOL_BUILD_FILE = """
load("//crosstool:error_gpu_disabled.bzl", "error_gpu_disabled")

error_gpu_disabled()
"""

def _create_dummy_repository(repository_ctx):
    # Set up BUILD file for rocm/.
    _tpl(
        repository_ctx,
        "rocm:build_defs.bzl",
        {
            "%{rocm_is_configured}": "False",
            "%{gpu_is_configured}": "if_true" if enable_cuda(repository_ctx) or enable_sycl(repository_ctx) else "if_false",
            "%{cuda_or_rocm}": "if_true" if enable_cuda(repository_ctx) else "if_false",
            "%{rocm_extra_copts}": "[]",
            "%{rocm_gpu_architectures}": "[]",
            "%{rocm_version_number}": "0",
            "%{rocm_hipblaslt}": "False",
            "%{single_gpu_rbe_pool}": repository_ctx.os.environ.get(_TF_ROCM_RBE_SINGLE_GPU_POOL, _DEFAULT_TF_ROCM_RBE_SINGLE_GPU_POOL),
            "%{multi_gpu_rbe_pool}": repository_ctx.os.environ.get(_TF_ROCM_RBE_MULTI_GPU_POOL, _DEFAULT_TF_ROCM_RBE_MULTI_GPU_POOL),
        },
    )
    _tpl(
        repository_ctx,
        "rocm:BUILD",
        {
            "%{hip_lib}": _lib_name("hip"),
            "%{rocblas_lib}": _lib_name("rocblas"),
            "%{hipblas_lib}": _lib_name("hipblas"),
            "%{miopen_lib}": _lib_name("miopen"),
            "%{rccl_lib}": _lib_name("rccl"),
            "%{hiprand_lib}": _lib_name("hiprand"),
            "%{hipsparse_lib}": _lib_name("hipsparse"),
            "%{roctracer_lib}": _lib_name("roctracer64"),
            "%{rocsolver_lib}": _lib_name("rocsolver"),
            "%{hipsolver_lib}": _lib_name("hipsolver"),
            "%{hipblaslt_lib}": _lib_name("hipblaslt"),
            "%{rocm_headers}": "",
        },
    )

    # Create dummy files for the ROCm toolkit since they are still required by
    # tensorflow/compiler/xla/stream_executor/rocm:rocm_rpath
    repository_ctx.file("rocm/hip/include/hip/hip_runtime.h", "")

    # Set up rocm_config.h, which is used by
    # tensorflow/compiler/xla/stream_executor/dso_loader.cc.
    _tpl(
        repository_ctx,
        "rocm:rocm_config.h",
        {
            "%{rocm_toolkit_path}": _DEFAULT_ROCM_TOOLKIT_PATH,
            "%{hipblaslt_flag}": "0",
        },
        "rocm/rocm_config/rocm_config.h",
    )

    # If rocm_configure is not configured to build with GPU support, and the user
    # attempts to build with --config=rocm, add a dummy build rule to intercept
    # this and fail with an actionable error message.
    repository_ctx.file(
        "crosstool/error_gpu_disabled.bzl",
        _DUMMY_CROSSTOOL_BZL_FILE,
    )
    repository_ctx.file("crosstool/BUILD", _DUMMY_CROSSTOOL_BUILD_FILE)

def _norm_path(path):
    """Returns a path with '/' and remove the trailing slash."""
    path = path.replace("\\", "/")
    if path[-1] == "/":
        path = path[:-1]
    return path

def _flag_enabled(repository_ctx, flag_name):
    return get_host_environ(repository_ctx, flag_name) == "1"

def _use_rocm_clang(repository_ctx):
    # Returns the flag if we need to use clang for the host.
    return _flag_enabled(repository_ctx, "TF_ROCM_CLANG")

def _tf_sysroot(repository_ctx):
    return get_host_environ(repository_ctx, _TF_SYSROOT, "")

def _compute_rocm_extra_copts(repository_ctx, amdgpu_targets):
    amdgpu_target_flags = ["--offload-arch=" +
                           amdgpu_target for amdgpu_target in amdgpu_targets]
    return str(amdgpu_target_flags)

def _canonical_path(p):
    parts = [x for x in p.split("/") if x != ""]
    return paths.join(*parts)

def _get_file_name(url):
    last_slash_index = url.rfind("/")
    return url[last_slash_index + 1:]

def _download_package(repository_ctx, pkg):
    file_name = _get_file_name(pkg["url"])

    print("Downloading {}".format(pkg["url"]))
    repository_ctx.report_progress("Downloading and extracting {}, expected hash is {}".format(pkg["url"], pkg["sha256"]))  # buildifier: disable=print
    repository_ctx.download_and_extract(
        url = pkg["url"],
        output = _DISTRIBUTION_PATH,
        sha256 = pkg["sha256"],
        type = "zip" if pkg["url"].endswith(".whl") else "",
    )

    if pkg.get("sub_package", None):
        repository_ctx.report_progress("Extracting {}".format(pkg["sub_package"]))  # buildifier: disable=print
        repository_ctx.extract(
            archive = "{}/{}".format(_DISTRIBUTION_PATH, pkg["sub_package"]),
            output = _DISTRIBUTION_PATH,
        )

    repository_ctx.delete(file_name)

def _remove_root_dir(path, root_dir):
    if path.startswith(root_dir + "/"):
        return path[len(root_dir) + 1:]
    return path

def _rocm_soversion(rocm_libs, name):
    lib = rocm_libs.get(name)
    return lib.soversion if lib != None else ""

def _windows_import_library(repository_ctx, rocm_root, rocm_libs, name):
    lib = rocm_libs[name]
    if lib.file_name.endswith(".lib"):
        return "%s/lib/%s" % (rocm_root, lib.file_name)

    alias_path = "import_libs/%s.lib" % name
    repository_ctx.symlink(lib.path, "rocm/" + alias_path)
    return alias_path

def _create_windows_rocm_repository(repository_ctx, rocm_config, tpl_paths):
    rocm_toolkit_path = _remove_root_dir(rocm_config.rocm_toolkit_path, "rocm")
    rocm_version_number = int(rocm_config.rocm_version_number)
    rocm_libs = _find_libs(repository_ctx, rocm_config, None)

    repository_ctx.template(
        "rocm/build_defs.bzl",
        tpl_paths["rocm:build_defs.bzl"],
        {
            "%{rocm_is_configured}": "True",
            "%{gpu_is_configured}": "if_true",
            "%{cuda_or_rocm}": "if_true",
            "%{rocm_extra_copts}": _compute_rocm_extra_copts(
                repository_ctx,
                rocm_config.amdgpu_targets,
            ),
            "%{single_gpu_rbe_pool}": repository_ctx.os.environ.get(_TF_ROCM_RBE_SINGLE_GPU_POOL, _DEFAULT_TF_ROCM_RBE_SINGLE_GPU_POOL),
            "%{multi_gpu_rbe_pool}": repository_ctx.os.environ.get(_TF_ROCM_RBE_MULTI_GPU_POOL, _DEFAULT_TF_ROCM_RBE_MULTI_GPU_POOL),
            "%{rocm_gpu_architectures}": str(rocm_config.amdgpu_targets),
            "%{rocm_version_number}": str(rocm_version_number),
            "%{rocm_hipblaslt}": "True",
        },
    )

    repository_ctx.template(
        "rocm/BUILD",
        tpl_paths["rocm:BUILD.windows"],
        {
            "%{rocm_root}": rocm_toolkit_path,
            "%{rocm_toolkit_path}": str(repository_ctx.path(rocm_config.rocm_toolkit_path)),
            "%{hipblas_interface_library}": _windows_import_library(repository_ctx, rocm_toolkit_path, rocm_libs, "hipblas"),
            "%{hipblaslt_interface_library}": _windows_import_library(repository_ctx, rocm_toolkit_path, rocm_libs, "hipblaslt"),
        },
    )

    rocm_config_defines = {
        "%{rocm_amdgpu_targets}": ",".join(
            ["\"%s\"" % c for c in rocm_config.amdgpu_targets],
        ),
        "%{rocm_toolkit_path}": rocm_config.install_path,
        "%{rocm_version_number}": rocm_config.rocm_version_number,
        "%{miopen_version_number}": rocm_config.miopen_version_number,
        "%{hipruntime_version_number}": rocm_config.hipruntime_version_number,
        "%{hipblaslt_flag}": "1",
        "%{hip_soversion_number}": _rocm_soversion(rocm_libs, "amdhip64"),
        "%{rocblas_soversion_number}": _rocm_soversion(rocm_libs, "rocblas"),
        "%{hipblaslt_soversion_number}": _rocm_soversion(rocm_libs, "hipblaslt"),
        "%{miopen_soversion_number}": _rocm_soversion(rocm_libs, "MIOpen"),
        "%{hipfft_soversion_number}": _rocm_soversion(rocm_libs, "hipfft"),
        "%{rocsolver_soversion_number}": _rocm_soversion(rocm_libs, "rocsolver"),
        "%{hipsolver_soversion_number}": _rocm_soversion(rocm_libs, "hipsolver"),
        "%{hipsparse_soversion_number}": _rocm_soversion(rocm_libs, "hipsparse"),
        "%{roctracer_soversion_number}": _rocm_soversion(rocm_libs, "roctracer64"),
        "%{rocrand_soversion_number}": _rocm_soversion(rocm_libs, "rocrand"),
    }
    repository_ctx.template(
        "rocm/rocm_config/rocm_config.h",
        tpl_paths["rocm:rocm_config.h"],
        rocm_config_defines,
    )
    repository_ctx.template(
        "rocm/rocm_config_hermetic/rocm_config.h",
        tpl_paths["rocm:rocm_config.h"],
        rocm_config_defines,
    )

    win_defines = _get_win_rocm_defines(repository_ctx, rocm_config)
    repository_ctx.template(
        "crosstool/BUILD",
        tpl_paths["crosstool:BUILD.rocm.windows"],
        win_defines,
    )
    repository_ctx.template(
        "crosstool/cc_toolchain_config.bzl",
        tpl_paths["crosstool:cc_toolchain_config.bzl"],
        {},
    )
    repository_ctx.file("crosstool/clang/bin/crosstool_wrapper_driver_is_not_gcc", "")

    cc = _get_msvc_compiler(repository_ctx)
    rocm_root = "external/local_config_rocm/" + rocm_config.rocm_toolkit_path
    clang_resource_dir = "external/local_config_rocm/" + _patch_windows_clang_resource_dir(repository_ctx, rocm_config)
    wrapper_defines = {
        "%{cpu_compiler}": cc,
        "%{hipcc_path}": rocm_root + "/bin/hipcc.exe",
        "%{rocm_root}": rocm_root,
        "%{clang_resource_dir}": clang_resource_dir,
        "%{rocm_amdgpu_targets}": ",".join(
            ["\"%s\"" % c for c in rocm_config.amdgpu_targets],
        ),
        "%{crosstool_verbose}": _crosstool_verbose(repository_ctx),
    }
    repository_ctx.template(
        "crosstool/windows/msvc_wrapper_for_nvcc.py",
        tpl_paths["crosstool:windows/msvc_wrapper_for_rocm.py"],
        wrapper_defines,
    )
    repository_ctx.file(
        "crosstool/windows/msvc_wrapper_for_nvcc.bat",
        "@echo off\r\n\"%s\" \"%%~dp0msvc_wrapper_for_nvcc.py\" %%*\r\n" %
        get_python_bin(repository_ctx),
    )
    repository_ctx.file("crosstool/wrapper/bin/msvc_nop.bat", "@echo off\r\nexit /b 0\r\n")

def _setup_rocm_distro_dir_impl(repository_ctx, rocm_distro):
    repository_ctx.file("rocm/.index")
    for pkg in rocm_distro.packages:
        _download_package(repository_ctx, pkg)

    for entry in rocm_distro.required_softlinks:
        repository_ctx.symlink(
            "{}/{}".format(_DISTRIBUTION_PATH, entry.target),
            "{}/{}".format(_DISTRIBUTION_PATH, entry.link),
        )
    bash_bin = get_bash_bin(repository_ctx)
    return _get_rocm_config(repository_ctx, bash_bin, _canonical_path("{}/{}".format(_DISTRIBUTION_PATH, rocm_distro.rocm_root)), "")

def _setup_rocm_distro_dir(repository_ctx):
    """Sets up the rocm hermetic installation directory to be used in hermetic build"""
    bash_bin = get_bash_bin(repository_ctx)
    rocm_distro_url = repository_ctx.os.environ.get(_ROCM_DISTRO_URL)
    if rocm_distro_url:
        rocm_distro_hash = repository_ctx.os.environ.get(_ROCM_DISTRO_HASH)
        if not rocm_distro_hash:
            fail("{} environment variable is required".format(_ROCM_DISTRO_HASH))
        rocm_distro_links = repository_ctx.os.environ.get(_ROCM_DISTRO_LINKS, "")
        rocm_distro = create_rocm_distro(rocm_distro_url, rocm_distro_hash, rocm_distro_links)
        return _setup_rocm_distro_dir_impl(repository_ctx, rocm_distro)

    rocm_distro = repository_ctx.os.environ.get(_ROCM_DISTRO_VERSION)
    if rocm_distro:
        return _setup_rocm_distro_dir_impl(repository_ctx, rocm_redist[rocm_distro])

    multiple_paths = repository_ctx.os.environ.get(_TF_ROCM_MULTIPLE_PATHS)
    if multiple_paths:
        paths_list = multiple_paths.split(":")
        for rocm_custom_path in paths_list:
            cmd = "find " + rocm_custom_path + "/* \\( -type f -o -type l \\)"
            result = execute(repository_ctx, [bash_bin, "-c", cmd]).stdout.strip().split("\n")
            for file_path in result:
                relative_path = file_path[len(rocm_custom_path):]
                symlink_path = _DISTRIBUTION_PATH + relative_path
                if files_exist(repository_ctx, [symlink_path], bash_bin)[0]:
                    fail("File already present: " + relative_path)
                else:
                    repository_ctx.symlink(file_path, symlink_path)
        llvm_path = repository_ctx.os.environ.get(_LLVM_PATH)
        if llvm_path:
            repository_ctx.symlink(llvm_path, _DISTRIBUTION_PATH + "/llvm")
            repository_ctx.symlink(llvm_path, _DISTRIBUTION_PATH + "/lib/llvm")
            repository_ctx.symlink(llvm_path + "/amdgcn", _DISTRIBUTION_PATH + "/amdgcn")
        return _get_rocm_config(repository_ctx, bash_bin, _DISTRIBUTION_PATH, _DISTRIBUTION_PATH)
    else:
        default_rocm_path = _DEFAULT_WINDOWS_ROCM_TOOLKIT_PATH if is_windows(repository_ctx) else _DEFAULT_ROCM_TOOLKIT_PATH
        rocm_path = repository_ctx.os.environ.get(_ROCM_TOOLKIT_PATH, repository_ctx.os.environ.get("HIP_PATH", default_rocm_path))
        repository_ctx.report_progress("Using local rocm installation {}".format(rocm_path))  # buildifier: disable=print
        repository_ctx.symlink(rocm_path, _DISTRIBUTION_PATH)
        return _get_rocm_config(repository_ctx, bash_bin, _DISTRIBUTION_PATH, default_rocm_path)

def _create_local_rocm_repository(repository_ctx):
    """Creates the repository containing files set up to build with ROCm."""

    tpl_paths = {labelname: _tpl_path(repository_ctx, labelname) for labelname in [
        "rocm:build_defs.bzl",
        "rocm:BUILD",
        "rocm:BUILD.windows",
        "crosstool:BUILD.rocm",
        "crosstool:BUILD.rocm.windows",
        "crosstool:hipcc_cc_toolchain_config.bzl",
        "crosstool:cc_toolchain_config.bzl",
        "crosstool:clang/bin/crosstool_wrapper_driver_rocm",
        "crosstool:windows/msvc_wrapper_for_rocm.py",
        "rocm:rocm_config.h",
    ]}

    rocm_config = _setup_rocm_distro_dir(repository_ctx)
    if is_windows(repository_ctx):
        _create_windows_rocm_repository(repository_ctx, rocm_config, tpl_paths)
        return

    rocm_version_number = int(rocm_config.rocm_version_number)

    # Copy header and library files to execroot.
    # rocm_toolkit_path
    rocm_toolkit_path = _remove_root_dir(rocm_config.rocm_toolkit_path, "rocm")

    bash_bin = get_bash_bin(repository_ctx)
    rocm_libs = _find_libs(repository_ctx, rocm_config, bash_bin)
    rocm_lib_srcs = []
    rocm_lib_outs = []
    for lib in rocm_libs.values():
        if lib:
            rocm_lib_srcs.append(lib.path)
            rocm_lib_outs.append("rocm/lib/" + lib.file_name)

    clang_offload_bundler_path = rocm_toolkit_path + "/llvm/bin/clang-offload-bundler"

    # Set up BUILD file for rocm/
    repository_ctx.template(
        "rocm/build_defs.bzl",
        tpl_paths["rocm:build_defs.bzl"],
        {
            "%{rocm_is_configured}": "True",
            "%{gpu_is_configured}": "if_true",
            "%{cuda_or_rocm}": "if_true",
            "%{rocm_extra_copts}": _compute_rocm_extra_copts(
                repository_ctx,
                rocm_config.amdgpu_targets,
            ),
            "%{single_gpu_rbe_pool}": repository_ctx.os.environ.get(_TF_ROCM_RBE_SINGLE_GPU_POOL, _DEFAULT_TF_ROCM_RBE_SINGLE_GPU_POOL),
            "%{multi_gpu_rbe_pool}": repository_ctx.os.environ.get(_TF_ROCM_RBE_MULTI_GPU_POOL, _DEFAULT_TF_ROCM_RBE_MULTI_GPU_POOL),
            "%{rocm_gpu_architectures}": str(rocm_config.amdgpu_targets),
            "%{rocm_version_number}": str(rocm_version_number),
            "%{rocm_hipblaslt}": "True",
        },
    )

    repository_dict = {
        "%{rocm_root}": rocm_toolkit_path,
        "%{rocm_toolkit_path}": str(repository_ctx.path(rocm_config.rocm_toolkit_path)),
        "%{rocm_rbe_docker_image}": repository_ctx.os.environ.get(_TF_ROCM_RBE_DOCKER_IMAGE, _DEFAULT_TF_ROCM_RBE_DOCKER_IMAGE),
    }

    is_rocm_clang = _use_rocm_clang(repository_ctx)
    tf_sysroot = _tf_sysroot(repository_ctx)

    multiple_paths = repository_ctx.os.environ.get(_TF_ROCM_MULTIPLE_PATHS)
    if multiple_paths:
        paths_list = multiple_paths.split(":")
        rocm_lib_paths = []
        for rocm_custom_path in paths_list:
            lib_path = rocm_custom_path + "/lib/"
            if files_exist(repository_ctx, [lib_path], bash_bin)[0] and not lib_path in rocm_lib_paths:
                rocm_lib_paths.append(lib_path)
        repository_dict["%{rocm_lib_paths}"] = ":".join(rocm_lib_paths)

    repository_ctx.template(
        "rocm/BUILD",
        tpl_paths["rocm:BUILD"],
        repository_dict,
    )

    # Set up crosstool/
    cc = find_cc(repository_ctx)

    host_compiler_includes = get_cxx_inc_directories(
        repository_ctx,
        cc,
        tf_sysroot,
    )

    # host_compiler_includes = get_cxx_inc_directories(repository_ctx, cc)

    rocm_defines = {}
    rocm_defines["%{builtin_sysroot}"] = tf_sysroot
    rocm_defines["%{compiler}"] = "clang"
    host_compiler_prefix = "/usr/bin"
    rocm_defines["%{host_compiler_prefix}"] = host_compiler_prefix
    rocm_defines["%{linker_bin_path}"] = rocm_config.rocm_toolkit_path + host_compiler_prefix
    rocm_defines["%{extra_no_canonical_prefixes_flags}"] = ""
    rocm_defines["%{unfiltered_compile_flags}"] = ""
    rocm_defines["%{rocm_hipcc_files}"] = "[]"
    rocm_defines["%{extra_no_canonical_prefixes_flags}"] = "\"-no-canonical-prefixes\""

    rocm_defines["%{unfiltered_compile_flags}"] = to_list_of_strings([
        "-DTENSORFLOW_USE_ROCM=1",
        "-D__HIP_PLATFORM_AMD__",
        "-DEIGEN_USE_HIP",
        "-DUSE_ROCM",
    ])

    rocm_defines["%{host_compiler_path}"] = "clang/bin/crosstool_wrapper_driver_is_not_gcc"

    rocm_defines["%{cxx_builtin_include_directories}"] = to_list_of_strings(
        host_compiler_includes + _rocm_include_path(repository_ctx, rocm_config, bash_bin),
    )

    verify_build_defines(rocm_defines)

    # Only expand template variables in the BUILD file
    repository_ctx.template(
        "crosstool/BUILD",
        tpl_paths["crosstool:BUILD.rocm"],
        rocm_defines,
    )

    # No templating of cc_toolchain_config - use attributes and templatize the
    # BUILD file.
    repository_ctx.template(
        "crosstool/cc_toolchain_config.bzl",
        tpl_paths["crosstool:hipcc_cc_toolchain_config.bzl"],
        rocm_defines,
    )

    repository_ctx.template(
        "crosstool/clang/bin/crosstool_wrapper_driver_is_not_gcc",
        tpl_paths["crosstool:clang/bin/crosstool_wrapper_driver_rocm"],
        {
            "%{cpu_compiler}": str(cc),
            "%{compiler_is_clang}": "True",
            "%{rocm_root}": "external/local_config_rocm/" + str(rocm_config.rocm_toolkit_path),
            "%{hipcc_env}": _hipcc_env(repository_ctx),
            "%{rocr_runtime_library}": "hsa-runtime64",
            "%{hip_runtime_library}": "amdhip64",
            "%{crosstool_verbose}": _crosstool_verbose(repository_ctx),
            "%{gcc_host_compiler_path}": str(cc),
            "%{rocm_amdgpu_targets}": ",".join(
                ["\"%s\"" % c for c in rocm_config.amdgpu_targets],
            ),
            "%{tmpdir}": get_host_environ(
                repository_ctx,
                _TMPDIR,
                "",
            ),
        },
    )

    # Set up rocm_config.h, which is used by
    # tensorflow/compiler/xla/stream_executor/dso_loader.cc.
    repository_ctx.template(
        "rocm/rocm_config/rocm_config.h",
        tpl_paths["rocm:rocm_config.h"],
        {
            "%{rocm_amdgpu_targets}": ",".join(
                ["\"%s\"" % c for c in rocm_config.amdgpu_targets],
            ),
            "%{rocm_toolkit_path}": rocm_config.install_path,
            "%{rocm_version_number}": rocm_config.rocm_version_number,
            "%{miopen_version_number}": rocm_config.miopen_version_number,
            "%{hipruntime_version_number}": rocm_config.hipruntime_version_number,
            "%{hipblaslt_flag}": "1",
            "%{hip_soversion_number}": rocm_libs["amdhip64"].soversion,
            "%{rocblas_soversion_number}": rocm_libs["rocblas"].soversion,
            "%{hipblaslt_soversion_number}": rocm_libs["hipblaslt"].soversion if rocm_libs["hipblaslt"] != None else "",
            "%{miopen_soversion_number}": rocm_libs["MIOpen"].soversion,
            "%{hipfft_soversion_number}": rocm_libs["hipfft"].soversion,
            "%{rocsolver_soversion_number}": rocm_libs["rocsolver"].soversion if rocm_libs["rocsolver"] != None else "",
            "%{hipsolver_soversion_number}": rocm_libs["hipsolver"].soversion if rocm_libs["hipsolver"] != None else "",
            "%{hipsparse_soversion_number}": rocm_libs["hipsparse"].soversion,
            "%{roctracer_soversion_number}": rocm_libs["roctracer64"].soversion,
            "%{rocrand_soversion_number}": rocm_libs["rocrand"].soversion,
        },
    )

    # Set up rocm_config.h, which is used by
    # tensorflow/compiler/xla/stream_executor/dso_loader.cc.
    repository_ctx.template(
        "rocm/rocm_config_hermetic/rocm_config.h",
        tpl_paths["rocm:rocm_config.h"],
        {
            "%{rocm_amdgpu_targets}": ",".join(
                ["\"%s\"" % c for c in rocm_config.amdgpu_targets],
            ),
            "%{rocm_toolkit_path}": str(repository_ctx.path(rocm_config.rocm_toolkit_path)),
            "%{rocm_version_number}": rocm_config.rocm_version_number,
            "%{miopen_version_number}": rocm_config.miopen_version_number,
            "%{hipruntime_version_number}": rocm_config.hipruntime_version_number,
            "%{hipblaslt_flag}": "1",
            "%{hip_soversion_number}": rocm_libs["amdhip64"].soversion,
            "%{rocblas_soversion_number}": rocm_libs["rocblas"].soversion,
            "%{hipblaslt_soversion_number}": rocm_libs["hipblaslt"].soversion if rocm_libs["hipblaslt"] != None else "",
            "%{miopen_soversion_number}": rocm_libs["MIOpen"].soversion,
            "%{hipfft_soversion_number}": rocm_libs["hipfft"].soversion,
            "%{rocsolver_soversion_number}": rocm_libs["rocsolver"].soversion if rocm_libs["rocsolver"] != None else "",
            "%{hipsolver_soversion_number}": rocm_libs["hipsolver"].soversion if rocm_libs["hipsolver"] != None else "",
            "%{hipsparse_soversion_number}": rocm_libs["hipsparse"].soversion,
            "%{roctracer_soversion_number}": rocm_libs["roctracer64"].soversion,
            "%{rocrand_soversion_number}": rocm_libs["rocrand"].soversion,
        },
    )

def _create_remote_rocm_repository(repository_ctx, remote_config_repo):
    """Creates pointers to a remotely configured repo set up to build with ROCm."""
    _tpl(
        repository_ctx,
        "rocm:build_defs.bzl",
        {
            "%{rocm_is_configured}": "True",
            "%{gpu_is_configured}": "if_true",
            "%{cuda_or_rocm}": "if_true",
            "%{rocm_extra_copts}": _compute_rocm_extra_copts(
                repository_ctx,
                [],  #_compute_capabilities(repository_ctx)
            ),
        },
    )
    repository_ctx.template(
        "rocm/BUILD",
        config_repo_label(remote_config_repo, "rocm:BUILD"),
        {},
    )
    repository_ctx.template(
        "rocm/build_defs.bzl",
        config_repo_label(remote_config_repo, "rocm:build_defs.bzl"),
        {},
    )
    repository_ctx.template(
        "rocm/rocm/rocm_config.h",
        config_repo_label(remote_config_repo, "rocm:rocm/rocm_config.h"),
        {},
    )
    repository_ctx.template(
        "crosstool/BUILD",
        config_repo_label(remote_config_repo, "crosstool:BUILD"),
        {},
    )
    repository_ctx.template(
        "crosstool/cc_toolchain_config.bzl",
        config_repo_label(remote_config_repo, "crosstool:cc_toolchain_config.bzl"),
        {},
    )
    repository_ctx.template(
        "crosstool/clang/bin/crosstool_wrapper_driver_is_not_gcc",
        config_repo_label(remote_config_repo, "crosstool:clang/bin/crosstool_wrapper_driver_is_not_gcc"),
        {},
    )

def _rocm_autoconf_impl(repository_ctx):
    """Implementation of the rocm_autoconf repository rule."""
    if not _enable_rocm(repository_ctx):
        _create_dummy_repository(repository_ctx)
    elif get_host_environ(repository_ctx, _TF_ROCM_CONFIG_REPO) != None:
        _create_remote_rocm_repository(
            repository_ctx,
            get_host_environ(repository_ctx, _TF_ROCM_CONFIG_REPO),
        )
    else:
        _create_local_rocm_repository(repository_ctx)

_ENVIRONS = [
    "TF_NEED_ROCM",
    "TF_ROCM_CLANG",
    "TF_NEED_CUDA",  # Needed by the `if_gpu_is_configured` macro
    "BAZEL_VC",
    "BAZEL_VS",
    "HIP_PATH",
    "HIP_PLATFORM",
    _ROCM_TOOLKIT_PATH,
    _TF_ROCM_AMDGPU_TARGETS,
    _ROCM_DISTRO_VERSION,
    _ROCM_DISTRO_URL,
    _ROCM_DISTRO_HASH,
    _ROCM_DISTRO_LINKS,
    _TF_ROCM_RBE_DOCKER_IMAGE,
    _TF_ROCM_RBE_SINGLE_GPU_POOL,
    _TF_ROCM_RBE_MULTI_GPU_POOL,
    _TF_ROCM_MULTIPLE_PATHS,
    "TMP",
]

remote_rocm_configure = repository_rule(
    implementation = _create_local_rocm_repository,
    environ = _ENVIRONS,
    remotable = True,
    attrs = {
        "environ": attr.string_dict(),
        "_find_rocm_config": attr.label(
            default = Label("//third_party/gpus:find_rocm_config.py"),
        ),
    },
)

rocm_configure = repository_rule(
    implementation = _rocm_autoconf_impl,
    environ = _ENVIRONS + [_TF_ROCM_CONFIG_REPO],
    attrs = {
        "_find_rocm_config": attr.label(
            default = Label("//third_party/gpus:find_rocm_config.py"),
        ),
    },
)
"""Detects and configures the local ROCm toolchain.

Add the following to your WORKSPACE FILE:

```python
rocm_configure(name = "local_config_rocm")
```

Args:
  name: A unique name for this workspace rule.
"""
