"""Repository rule for Python autoconfiguration.
"""

load("@python_version_repo//:py_version.bzl", "HERMETIC_PYTHON_VERSION")
load(
    "@xla//third_party/remote_config:common.bzl",
    "BAZEL_SH",
    "PYTHON_BIN_PATH",
    "PYTHON_LIB_PATH",
)

def _get_python_interpreter():
    python_toolchain_name = "python_{version}_host".format(
        version = HERMETIC_PYTHON_VERSION.replace(".", "_"),
    )
    return "@{}//:python".format(python_toolchain_name)

def _normalize_path(path):
    return path.replace("\\", "/")

def _is_python_interpreter_path(value):
    if len(value) >= 3 and value[1:3] == ":/":
        return True
    if value.startswith("/"):
        return True
    return False

def _get_configured_python_interpreter(repository_ctx):
    python_bin_path = repository_ctx.attr.environ.get(PYTHON_BIN_PATH)
    if not python_bin_path:
        python_bin_path = repository_ctx.os.environ.get(PYTHON_BIN_PATH)
    if python_bin_path:
        return _normalize_path(python_bin_path)
    return repository_ctx.attr.python_interpreter

def _get_python_interpreter_attr(repository_ctx):
    python_interpreter = _get_configured_python_interpreter(repository_ctx)
    if _is_python_interpreter_path(python_interpreter):
        return "interpreter_path = \"%s\"," % python_interpreter
    return "interpreter = \"%s\"," % python_interpreter

def _create_local_python_repository(repository_ctx):
    """Creates the repository containing files set up to build with Python."""

    platform_constraint = ""
    if repository_ctx.attr.platform_constraint:
        platform_constraint = "\"%s\"" % repository_ctx.attr.platform_constraint
    repository_ctx.template(
        "BUILD",
        repository_ctx.attr.build_tpl,
        {
            "%{PLATFORM_CONSTRAINT}": platform_constraint,
            "%{PYTHON_INTERPRETER_ATTR}": _get_python_interpreter_attr(repository_ctx),
        },
    )

def _python_autoconf_impl(repository_ctx):
    """Implementation of the python_autoconf repository rule."""
    _create_local_python_repository(repository_ctx)

_ENVIRONS = [
    BAZEL_SH,
    PYTHON_BIN_PATH,
    PYTHON_LIB_PATH,
]

local_python_configure = repository_rule(
    implementation = _create_local_python_repository,
    environ = _ENVIRONS,
    attrs = {
        "environ": attr.string_dict(),
        "platform_constraint": attr.string(),
        "build_tpl": attr.label(default = Label("//third_party/py:BUILD.tpl")),
        "python_interpreter": attr.string(default = _get_python_interpreter()),
    },
)

remote_python_configure = repository_rule(
    implementation = _create_local_python_repository,
    environ = _ENVIRONS,
    remotable = True,
    attrs = {
        "environ": attr.string_dict(),
        "platform_constraint": attr.string(),
        "build_tpl": attr.label(default = Label("//third_party/py:BUILD.tpl")),
        "python_interpreter": attr.string(default = _get_python_interpreter()),
    },
)

python_configure = repository_rule(
    implementation = _python_autoconf_impl,
    environ = _ENVIRONS,
    attrs = {
        "environ": attr.string_dict(),
        "platform_constraint": attr.string(),
        "build_tpl": attr.label(default = Label("//third_party/py:BUILD.tpl")),
        "python_interpreter": attr.string(default = _get_python_interpreter()),
    },
)
"""Detects and configures the local Python.

Add the following to your WORKSPACE FILE:

```python
python_configure(name = "local_config_python")
```

Args:
  name: A unique name for this workspace rule.
"""
