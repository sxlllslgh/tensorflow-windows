load("@bazel_skylib//:bzl_library.bzl", "bzl_library")
load("@bazel_skylib//rules:common_settings.bzl", "string_flag")

licenses(["restricted"])

package(default_visibility = ["//visibility:private"])

string_flag(
    name = "rocm_path_type",
    build_setting_default = "system",
    values = [
        "hermetic",
        "multiple",
        "system",
    ],
)

config_setting(
    name = "build_hermetic",
    flag_values = {
        ":rocm_path_type": "hermetic",
    },
)

config_setting(
    name = "multiple_rocm_paths",
    flag_values = {
        ":rocm_path_type": "multiple",
    },
)

config_setting(
    name = "using_hipcc",
    values = {
        "define": "using_rocm_hipcc=true",
    },
)

cc_library(
    name = "config",
    hdrs = ["rocm_config/rocm_config.h"],
    include_prefix = "rocm",
    strip_include_prefix = "rocm_config",
)

cc_library(
    name = "config_hermetic",
    hdrs = ["rocm_config_hermetic/rocm_config.h"],
    include_prefix = "rocm",
    strip_include_prefix = "rocm_config_hermetic",
)

cc_library(
    name = "rocm_config",
    visibility = ["//visibility:public"],
    deps = [":config"],
)

cc_library(
    name = "rocm_headers_includes",
    hdrs = glob(["%{rocm_root}/include/**"]),
    strip_include_prefix = "%{rocm_root}/include",
)

cc_library(
    name = "rocm_headers",
    hdrs = glob([
        "%{rocm_root}/include/**",
        "%{rocm_root}/lib/clang/**/*.h",
        "%{rocm_root}/lib/clang/**/*.inc",
    ]),
    defines = [
        "__HIP_PLATFORM_AMD__",
        "EIGEN_USE_HIP",
        "TENSORFLOW_USE_ROCM=1",
    ],
    include_prefix = "rocm",
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":rocm_config",
        ":rocm_headers_includes",
        ":rocm_rpath",
    ],
)

cc_library(
    name = "rocm",
    visibility = ["//visibility:public"],
    deps = [
        ":hip",
        ":hipblas",
        ":hipblaslt",
        ":hipfft",
        ":hiprand",
        ":hipsolver",
        ":hipsparse",
        ":rocblas",
        ":rocm_config",
        ":rocrand",
        ":rocsolver",
        ":rocsparse",
    ],
)

cc_library(
    name = "rocm_rpath",
    visibility = ["//visibility:public"],
)

cc_library(
    name = "hip",
    visibility = ["//visibility:public"],
    deps = [
        ":rocm_hip",
        ":rocm_rpath",
    ],
)

cc_import(
    name = "amdhip64_import",
    interface_library = "%{rocm_root}/lib/amdhip64.lib",
    system_provided = True,
)

cc_import(
    name = "hiprtc_import",
    interface_library = "%{rocm_root}/lib/hiprtc.lib",
    system_provided = True,
)

cc_import(
    name = "hiprtc_builtins_import",
    interface_library = "%{rocm_root}/lib/hiprtc-builtins.lib",
    system_provided = True,
)

cc_library(
    name = "rocm_hip",
    hdrs = glob(["%{rocm_root}/include/hip/**"]),
    data = glob([
        "%{rocm_root}/bin/amdhip64*.dll",
        "%{rocm_root}/bin/hiprtc*.dll",
        "%{rocm_root}/bin/hiprtc-builtins*.dll",
    ]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":amd_comgr",
        ":amdhip64_import",
        ":hiprtc_builtins_import",
        ":hiprtc_import",
        ":rocm_config",
        ":system_libs",
    ],
)

cc_library(
    name = "hip_runtime",
    visibility = ["//visibility:public"],
    deps = [":rocm_hip"],
)

cc_import(
    name = "rocblas_import",
    interface_library = "%{rocm_root}/lib/rocblas.lib",
    system_provided = True,
)

cc_library(
    name = "rocblas",
    hdrs = glob(["%{rocm_root}/include/rocblas/**"]),
    data = glob([
        "%{rocm_root}/bin/rocblas*.dll",
        "%{rocm_root}/lib/rocblas/**",
    ]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":hipblaslt",
        ":rocblas_import",
        ":rocm_config",
    ],
)

cc_import(
    name = "rocfft_import",
    interface_library = "%{rocm_root}/lib/rocfft.lib",
    system_provided = True,
)

cc_library(
    name = "rocfft",
    data = glob(["%{rocm_root}/bin/rocfft*.dll"]),
    visibility = ["//visibility:public"],
    deps = [
        ":rocfft_import",
        ":rocm_config",
    ],
)

cc_import(
    name = "hipfft_import",
    interface_library = "%{rocm_root}/lib/hipfft.lib",
    system_provided = True,
)

cc_library(
    name = "hipfft",
    hdrs = glob(["%{rocm_root}/include/hipfft/**"]),
    data = glob(["%{rocm_root}/bin/hipfft*.dll"]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":hipfft_import",
        ":rocfft",
        ":rocm_config",
    ],
)

cc_import(
    name = "hiprand_import",
    interface_library = "%{rocm_root}/lib/hiprand.lib",
    system_provided = True,
)

cc_library(
    name = "hiprand",
    hdrs = glob(["%{rocm_root}/include/hiprand/**"]),
    data = glob(["%{rocm_root}/bin/hiprand*.dll"]),
    include_prefix = "rocm",
    includes = [
        "%{rocm_root}/include",
        "%{rocm_root}/include/rocrand",
    ],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":hiprand_import",
        ":rocm_config",
        ":rocrand",
    ],
)

cc_library(
    name = "miopen",
    visibility = ["//visibility:public"],
    deps = [":rocm_config"],
)

cc_library(
    name = "rccl",
    visibility = ["//visibility:public"],
    deps = [":rocm_config"],
)

bzl_library(
    name = "build_defs_bzl",
    srcs = ["build_defs.bzl"],
    visibility = ["//visibility:public"],
)

cc_library(
    name = "rocprim",
    srcs = [
        "%{rocm_root}/include/hipcub/hipcub_version.hpp",
        "%{rocm_root}/include/rocprim/rocprim_version.hpp",
    ],
    hdrs = glob([
        "%{rocm_root}/include/hipcub/**",
        "%{rocm_root}/include/rocprim/**",
    ]),
    include_prefix = "rocm",
    includes = [
        "%{rocm_root}/include/hipcub",
        "%{rocm_root}/include/rocprim",
    ],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":rocm_config",
        ":rocm_headers",
    ],
)

cc_import(
    name = "hipsparse_import",
    interface_library = "%{rocm_root}/lib/hipsparse.lib",
    system_provided = True,
)

cc_library(
    name = "hipsparse",
    hdrs = glob(["%{rocm_root}/include/hipsparse/**"]),
    data = glob(["%{rocm_root}/bin/hipsparse*.dll"]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":hipsparse_import",
        ":rocm_config",
        ":rocsparse",
    ],
)

cc_library(
    name = "roctracer",
    visibility = ["//visibility:public"],
    deps = [":rocm_config"],
)

cc_library(
    name = "rocprofiler-sdk",
    visibility = ["//visibility:public"],
    deps = [":rocm_config"],
)

cc_import(
    name = "rocsolver_import",
    interface_library = "%{rocm_root}/lib/rocsolver.lib",
    system_provided = True,
)

cc_library(
    name = "rocsolver",
    hdrs = glob(["%{rocm_root}/include/rocsolver/**"]),
    data = glob(["%{rocm_root}/bin/rocsolver*.dll"]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":rocsolver_import",
        ":rocm_config",
    ],
)

cc_import(
    name = "rocsparse_import",
    interface_library = "%{rocm_root}/lib/rocsparse.lib",
    system_provided = True,
)

cc_library(
    name = "rocsparse",
    hdrs = glob(["%{rocm_root}/include/rocsparse/**"]),
    data = glob(["%{rocm_root}/bin/rocsparse*.dll"]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":rocm_config",
        ":rocsparse_import",
    ],
)

cc_import(
    name = "hipsolver_import",
    interface_library = "%{rocm_root}/lib/hipsolver.lib",
    system_provided = True,
)

cc_library(
    name = "hipsolver",
    hdrs = glob(["%{rocm_root}/include/hipsolver/**"]),
    data = glob(["%{rocm_root}/bin/hipsolver*.dll"]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":hipsolver_import",
        ":rocm_config",
        ":rocsolver",
        ":rocsparse",
    ],
)

cc_import(
    name = "hipblas_import",
    interface_library = "%{hipblas_interface_library}",
    system_provided = True,
)

cc_library(
    name = "hipblas",
    hdrs = glob(["%{rocm_root}/include/hipblas/**"]),
    data = glob(["%{rocm_root}/bin/*hipblas*.dll"]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":hipblas_import",
        ":hipblas-common",
        ":rocm_config",
    ],
)

cc_library(
    name = "hipblas-common",
    hdrs = glob(["%{rocm_root}/include/hipblas-common/**"]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [":rocm_config"],
)

cc_library(
    name = "rocm-core",
    visibility = ["//visibility:public"],
    deps = [":rocm_config"],
)

cc_import(
    name = "hipblaslt_import",
    interface_library = "%{hipblaslt_interface_library}",
    system_provided = True,
)

cc_library(
    name = "hipblaslt",
    hdrs = glob([
        "%{rocm_root}/include/hipblaslt/**",
        "%{rocm_root}/include/hipblaslt-version.h",
    ]),
    data = glob([
        "%{rocm_root}/bin/*hipblaslt*.dll",
        "%{rocm_root}/lib/hipblaslt/**",
    ]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":hipblaslt_import",
        ":hip_runtime",
        ":rocm_config",
    ],
)

cc_import(
    name = "rocrand_import",
    interface_library = "%{rocm_root}/lib/rocrand.lib",
    system_provided = True,
)

cc_library(
    name = "rocrand",
    hdrs = glob(["%{rocm_root}/include/rocrand/**"]),
    data = glob(["%{rocm_root}/bin/rocrand*.dll"]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":rocm_config",
        ":rocrand_import",
    ],
)

cc_library(
    name = "rocprofiler_register",
    visibility = ["//visibility:public"],
    deps = [":rocm_config"],
)

cc_import(
    name = "amd_comgr_import",
    interface_library = "%{rocm_root}/lib/amd_comgr_3.lib",
    system_provided = True,
)

cc_library(
    name = "amd_comgr_dynamic",
    hdrs = glob(["%{rocm_root}/include/amd_comgr/**"]),
    data = glob(["%{rocm_root}/bin/amd_comgr*.dll"]),
    include_prefix = "rocm",
    includes = ["%{rocm_root}/include"],
    strip_include_prefix = "%{rocm_root}",
    visibility = ["//visibility:public"],
    deps = [
        ":amd_comgr_import",
        ":rocm_config",
        ":system_libs",
    ],
)

alias(
    name = "amd_comgr_static",
    actual = ":amd_comgr_dynamic",
    visibility = ["//visibility:public"],
)

alias(
    name = "amd_comgr",
    actual = ":amd_comgr_dynamic",
    visibility = ["//visibility:public"],
)

cc_library(
    name = "rocm_smi",
    visibility = ["//visibility:public"],
    deps = [":rocm_config"],
)

cc_library(
    name = "system_libs",
    visibility = ["//visibility:public"],
)

filegroup(
    name = "rocm_root",
    srcs = glob(["%{rocm_root}/**"]),
    visibility = ["//visibility:public"],
)

filegroup(
    name = "toolchain_data",
    srcs = glob([
        "%{rocm_root}/amdgcn/**",
        "%{rocm_root}/bin/**",
        "%{rocm_root}/include/**",
        "%{rocm_root}/lib/**",
    ]),
    visibility = ["//visibility:public"],
)

filegroup(
    name = "all_files",
    srcs = [":toolchain_data"],
    visibility = ["//visibility:public"],
)

filegroup(
    name = "rocminfo",
    srcs = glob(["%{rocm_root}/bin/rocminfo.exe"]),
    visibility = ["//visibility:public"],
)

platform(
    name = "windows_x64",
    constraint_values = [
        "@platforms//cpu:x86_64",
        "@platforms//os:windows",
    ],
    visibility = ["//visibility:public"],
)

platform(
    name = "linux_x64",
    constraint_values = [
        "@platforms//cpu:x86_64",
        "@platforms//os:linux",
    ],
    visibility = ["//visibility:public"],
)
