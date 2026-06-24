"""Provides the repository macro to import raft."""

load("//third_party:repo.bzl", "tf_http_archive", "tf_mirror_urls")

def repo():
    """Imports raft."""

    RAFT_VERSION = "25.08.00"
    RAFT_SHA256 = "032dce57b297e121352a1556bd9021410be30fcf319e158592f615e1990b2e58"

    tf_http_archive(
        name = "raft",
        sha256 = RAFT_SHA256,
        strip_prefix = "raft-{version}".format(version = RAFT_VERSION),
        urls = tf_mirror_urls("https://github.com/rapidsai/raft/archive/refs/tags/v{version}.tar.gz".format(version = RAFT_VERSION)),
        build_file = "//third_party/raft:raft.BUILD",
        patch_file = [
            "//third_party/raft:remove_root_version_header_collision.patch",
            "//third_party/raft:cudart_utils.hpp.patch",
            "//third_party/raft:msvc_execinfo_guard.patch",
            "//third_party/raft:vectorized.cuh.patch",
        "//third_party/raft:msvc_windows_type_widths.patch",
        "//third_party/raft:msvc_mdspan_dynamic_extents.patch",
        "//third_party/raft:clang_cuda_intrinsics.h.patch",
            "//third_party/raft:pr-2807.patch",
            "//third_party/raft:logger_macros.hpp.patch",
            "//third_party/raft:msvc_mdspan_template_requires.patch",
            "//third_party/raft:msvc_mdspan_layout_padded_overloads.patch",
            "//third_party/raft:msvc_mdspan_constructor_sfinae.patch",
            "//third_party/raft:select_k_runner.hpp.patch",
            "//third_party/raft:select_k_runner.cu.cc.patch",
            "//third_party/raft:select_k_smoke_test.cu.cc.patch",
        ],
    )
