# Repository instructions

Read [README.md](README.md), [CONTRIBUTING.md](CONTRIBUTING.md),
[SECURITY.md](SECURITY.md) and the affected implementation/specs. Preserve
unrelated changes and local configuration. Never push Git refs or change
repository visibility. A review does not authorize charges, refunds, provider
accounts, deployment or release operations.

## Skills and discovery

Canonical skills belong in tracked `.agents/skills/<name>/SKILL.md`. Select
them automatically from their descriptions and read each selected body before
acting; the user never needs a slash command. Keep implicit invocation enabled.
Use [security-review](.agents/skills/security-review/SKILL.md) for requested
security audits or changes to payment/refund authority, callbacks, credentials,
replay and external-effect identity. Ordinary storefront presentation remains
outside that workflow unless it changes such a boundary.

Codex discovers `.agents/skills`. A client without discovery must inspect the
descriptions and load matching files itself. Expose skills to Claude through
ignored individual `.claude/skills/<name>` directory symlinks pointing to
`../../.agents/skills/<name>`; preserve local entries and repair only owned links.
Keep client settings ignored and avoid hooks or instruction wrappers.

Use existing metadata/reference/discovery and semantic routing checks for
guidance-only edits. Do not install gems, create a sandbox store or contact Nexi
merely to validate instructions. Runtime changes follow CONTRIBUTING; synthetic
provider tests and real payment qualification are different evidence.
