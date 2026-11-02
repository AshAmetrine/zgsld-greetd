ZGSLD-GREETD(8) "https://github.com/ashametrine/zgsld-greetd"

# NAME

zgsld-greetd - greetd-compatible display manager daemon

# SYNOPSIS

*zgsld-greetd* [_options_]

# DESCRIPTION

A greetd-compatible display manager daemon built with ZGSLD.

# OPTIONS

*-c*, *--config* _path_
	Read the TOML configuration from _path_.

*--vt* _vt_
	Override the configured virtual terminal. Accepts a VT number, *current*,
	*next*, or *none*.

*-h*, *--help*
	Print usage information and exit.

*-v*, *--version*
	Print the version and exit.

# FILES

_/etc/greetd/config.toml_
	Default configuration file.
