"""Contains embed_files build rule."""

load("//xla/tsl:package_groups.bzl", "DEFAULT_LOAD_VISIBILITY")
load("//xla/tsl/platform:rules_cc.bzl", "cc_library")

visibility(DEFAULT_LOAD_VISIBILITY)

def embed_files(name, srcs, cpp_namespace = "", compatible_with = None, **kwargs):
    """Compiles srcs into a cc_library with functions returning embedded file data.

    Example:
        embed_files(
            name = "embed_some_file",
            srcs = ["file1.txt", "file2.txt"],
            cpp_namespace = "my_namespace",
        )

    will generate a cc_library with the following functions:

        const std::string& get_file1();
        const std::string& get_file2();

    Args:
        name: name for the generated cc_library target
        srcs: files to embed
        cpp_namespace: If set, the generated code will be wrapped in this namespace
        compatible_with: The `compatible_with` attribute to pass to the generated targets.
        **kwargs: keyword arguments passed onto the generated cc_library() rule.
    """

    namespace_open = ""
    namespace_close = ""
    if cpp_namespace:
        namespace_open = "namespace " + cpp_namespace + " { "
        namespace_close = "}  // namespace " + cpp_namespace + "\n"

    native.genrule(
        name = name + "_gen",
        srcs = srcs,
        outs = [
            name + ".cc",
            name + ".h",
        ],
        cmd = """
            $(location //xla/backends/gpu/target_config:embed_files_tool) \
                --header $(location {name}.h) \
                --source $(location {name}.cc) \
                --guard {guard} \
                --namespace "{cpp_namespace}" \
                $(SRCS)
        """.format(
            name = name,
            guard = name.upper() + "_H_",
            cpp_namespace = cpp_namespace,
        ),
        compatible_with = compatible_with,
        tools = ["//xla/backends/gpu/target_config:embed_files_tool"],
    )

    cc_library(
        name = name,
        srcs = [name + ".cc"],
        hdrs = [name + ".h"],
        compatible_with = compatible_with,
        **kwargs
    )
