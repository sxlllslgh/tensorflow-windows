# This file is expanded from a template by rocm_configure.bzl.

load(":cc_toolchain_config.bzl", "cc_toolchain_config")

licenses(["restricted"])

package(default_visibility = ["//visibility:public"])

cc_toolchain_suite(
    name = "toolchain",
    toolchains = {
        "x64_windows|msvc-cl": ":cc-compiler-windows",
        "x64_windows": ":cc-compiler-windows",
    },
)

cc_toolchain(
    name = "cc-compiler-windows",
    all_files = ":windows_msvc_wrapper_files",
    compiler_files = ":windows_msvc_wrapper_files",
    ar_files = ":windows_msvc_wrapper_files",
    as_files = ":windows_msvc_wrapper_files",
    dwp_files = ":empty",
    linker_files = ":windows_msvc_wrapper_files",
    objcopy_files = ":empty",
    strip_files = ":empty",
    supports_param_files = 1,
    toolchain_config = ":cc-compiler-windows-config",
    toolchain_identifier = "local_windows_rocm",
)

cc_toolchain_config(
    name = "cc-compiler-windows-config",
    builtin_include_directories = [%{cxx_builtin_include_directories}],
    compiler = "msvc",
    cpu = "x64_windows",
    msvc_cl_path = "windows/msvc_wrapper_for_nvcc.bat",
    msvc_env_include = "%{msvc_env_include}",
    msvc_env_lib = "%{msvc_env_lib}",
    msvc_env_path = "%{msvc_env_path}",
    msvc_env_tmp = "%{msvc_env_tmp}",
    msvc_lib_path = "%{msvc_lib_path}",
    msvc_link_path = "%{msvc_link_path}",
    msvc_ml_path = "%{msvc_ml_path}",
)

filegroup(
    name = "empty",
    srcs = [],
)

filegroup(
    name = "windows_msvc_wrapper_files",
    srcs = glob(["windows/msvc_*"]) + [
        "wrapper/bin/msvc_nop.bat",
        "@local_config_rocm//rocm:toolchain_data",
    ],
)
