# Security Policy

## Supported versions

`daiku.nvim` is pre-1.0. Security fixes ship on the `main` branch and in new
releases only.

## Reporting a vulnerability

Please do not open a public issue for security problems.

Report privately through GitHub: go to the
[Security tab](https://github.com/btdstudio/daiku.nvim/security/advisories/new)
and choose **Report a vulnerability**.

Include what you found, how to reproduce it, and the affected commit or Neovim
version. This is a small project maintained in spare time; you can expect an
acknowledgement within a few days. Once a fix is available, the advisory will
be published and you will be credited unless you prefer otherwise.

## Scope

In scope: the `daiku.nvim` Lua modules and plugin entrypoint, including how it
invokes the `daiku` CLI via `vim.system`, parses JSON output, watches
workspaces, and opens files into Neovim buffers.

Out of scope: vulnerabilities in the `daiku` CLI itself (report those on
[btdstudio/daiku](https://github.com/btdstudio/daiku/security/advisories/new))
or in third-party markdown/UI plugins.
