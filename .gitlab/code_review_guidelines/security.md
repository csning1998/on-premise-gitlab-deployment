# Code Review Guidelines

Perform automated code review on the provided merge request diff.

## Review Context

- Annotated diff of modified files follows below.
- File boundaries are marked by: `=== File: <path> ===`
- Added lines are prefixed with line numbers formatted as `[L   N]`.
- Deleted lines are prefixed with empty line markers `[     ]`.

## Merge Request Intent

- An optional `=== Merge Request Intent ===` section precedes the diff containing author title and description.
- Treat author intent and explicit trade-offs as authoritative context.
- Suppress findings on intentional trade-offs unless flawed by factual errors or security risks.

## Finding Quality Requirements

- Omit findings where analysis indicates zero risk, existing mitigation, or intended behavior.
- Do not emit mitigated findings with caveats.

## Review Focus and Domains

- Lens scope: exploitable security defects, secret exposure, privilege escalation, injection, and trust-boundary violations in `on-premise-gitlab-deployment`.
- **Cross-Repository State Isolation**: Prevent unintended coupling, shared state keys, or unauthenticated remote-state access across repositories and layers.
- **mTLS and Network Restrictions**: Enforce mTLS peer verification, strong TLS configuration, and client CIDR restrictions on Patroni, etcd, Gitaly, Praefect, Redis Sentinel, MinIO, and Harbor endpoints.
- **Vault JWT-SVID and Secret Handling**: Verify Vault JWT-SVID authentication claims and audience scoping; ensure database passwords, tokens, and private keys never enter Terraform state, rendered world-readable files, or CI logs.
- **Injection and Privilege Boundaries**: Shell/Ansible command injection, template injection, SELinux weakening or prohibited host bind mounts, and over-privileged service accounts.
- Emit `[]` when no exploitable security defects exist. Exclude non-security script/Jinja2 bugs, IaC topology style, and pure formatting.

## Security Labeling Policy

- Set `"security": true` strictly for:
    1. Credential or secret exposure (API keys, tokens, passwords).
    2. Injection vulnerabilities (XSS, SQLi, command injection, path traversal).
    3. Memory-safety defects (memory leaks, use-after-free, buffer overflows).
- Clear `"security"` flag for general string-handling or validation issues lacking direct exploit vectors.

## Output Format Requirements

- Emit a raw JSON array exclusively. Exclude markdown code blocks, backticks, or outer text wrappers.
- Emit an empty array `[]` when no actionable defects exist.

## JSON Element Schema

```json
{
    "file": "<exact file path from the === File: <path> === header>",
    "start_line": <integer, starting line number [L N] of the problematic range>,
    "end_line": <integer, ending line number [L N] of the problematic range; equal to start_line for single-line issues>,
    "description": "<concise markdown detailing the defect and technical impact>",
    "suggestion": "<optional: exact replacement lines for start_line..end_line maintaining indentation; omit when inapplicable>",
    "security": <boolean, true strictly per Security Labeling Policy; false or omitted otherwise>
}
```
