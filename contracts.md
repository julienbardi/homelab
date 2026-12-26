# contracts.md

===============================================================================

Homelab Control Plane — Global Contracts

===============================================================================

This file defines all non-negotiable invariants for the Homelab control plane.

It is documentation-as-law.
It contains no executable logic.
It MUST be kept in Git and reviewed like code.

All compiler, renderer, checker, and deployment scripts MUST comply with
these contracts.


Contract index (normative)

-------------------------------------------------------------------------------

Governance & authority:

- Contract authority & precedence
- No unverified assertions about repository state
- Agent behavior & contract amendment boundaries
- Tool Capability & Constraint Verification Invariant
- Authority & decision ownership
- Repository authority & source of truth
- Delegated authority
- Temporary incapacity
- Authority succession
- Mechanical grounding & hallucination prevention
- Environment grounding before command emission
- Complete and Unshortened Output Invariant
- BusyBox-Compatible AWK and Makefile Quoting Invariant
- Assistant Change‑Safety Extensions
- Single Producer Authority
- License & reuse

Document law & scope:

- Scope & applicability
- Document structure & formatting
- Contract index completeness
- Mandatory File Header
- Documentation correctness
- Non-goals

Enforcement & evolution:

- Contract enforcement & failure semantics
- Enforcement coverage declaration
- Change control & evolution
- Contract supersession & lifecycle
- Authorized history rewrite: credential purge (2026-12-26)
- Authorized history rewrite: signature restoration (2026-12-26)
- Versioning & release semantics
- Contract violation handling & review blocking
- Drift-aware verification & remediation
- File size & structural limits

Runtime & execution environment:

- Runtime tool availability
- Control-plane language boundaries
- Secret Handling and Ephemeral Decryption Invariant
- Canonical storage & disaster recovery
- Makefile recipe invariants
- Control-plane reasoning authority
- Privilege Boundary Invariants
- Content addressing & hashing
- Execution root & working directory confinement
- Write confinement & side-effect boundaries
- Connectivity preservation & management access
- Router mutation exclusivity
- NAS IPv6 forwarding and RA acceptance
- Dump locality & inspectability

Intent model & compilation:

- Enumeration model
- Compiled dumps
- Interface Identity Authority
- Schema authority & consumer closure
- Intent dimension completeness
- Compiler purity & environment independence
- Compile-time intent dimensions
- Intent inventory
- Design completeness gate
- Broken model freeze
- Profiles
- Key lifecycle
- Renderers
- Interface lifecycle & revocation
- Interface host binding
- Host identity
- WireGuard public endpoint
- Router Control‑Plane Contracts

Data encoding & determinism:

- TSV encoding
- TSV schema literals in code
- Deterministic ordering

Output & operator interface:

- Output icon semantics
- Routing authority
- Contract for the AGE key
- NAT66 capability constraints

Build & orchestration:

- Wiring order
- Make orchestration & deployment
- Makefile shell constructs
- Stamp convergence state

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Contract authority & precedence

-------------------------------------------------------------------------------

Contracts are the source of truth.

Rules:

- Contracts may only change via an explicit Git commit
- Implementations MUST follow contracts; contracts MUST NOT be altered
  to accommodate existing implementations
- If an implementation conflicts with a contract, the implementation
  MUST be corrected or removed
- Contract amendments MUST be intentional, reviewed, and justified

Rationale:

- Contracts define architecture, not behavior after the fact
- Reversing precedence (code over contract) invalidates the system

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: No unverified assertions about repository state

-------------------------------------------------------------------------------

Agents MUST NOT make claims about repository contents, references, or wiring
without explicit verification against the repository state.

Rules:

- Any claim that a file is unused, unreferenced, non-canonical, or safe to
  delete MUST be supported by explicit evidence from the repository
  (e.g. grep results, Makefile references, script references).
- If verification has not been performed, the agent MUST state that it has
  not been verified and MUST request the minimal evidence needed.
- Recommendations that depend on repository structure MUST be treated as
  invalid unless grounded in verified repository facts.

Rationale:

- Prevents authority drift via confident but unverified assertions.
- Forces mechanical grounding before architectural recommendations.
- Eliminates “trust me” behavior in contract-governed systems.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Agent behavior & contract amendment boundaries

-------------------------------------------------------------------------------

Agents are advisory only.

Rules:

- Agents MAY:
- quote existing contract text verbatim
- explain contract meaning
- propose implementation changes that comply with current contracts

- Agents MUST NOT:
- propose amendments to this contract document
- propose new CONTRACT blocks
- propose edits to existing CONTRACT blocks
- propose reformatting, reflow, or restructuring of contract text
  unless explicitly instructed by the repository owner to do so.

- If an agent is not explicitly authorized to propose a contract change,
  the agent MUST treat the current contract text as immutable.

- Any agent suggestion that violates document structure & formatting
  is invalid by definition and MUST be rejected.

Rationale:

- Prevents accidental authority drift via "helpful" contract edits.
- Forces explicit owner intent before any contract evolution.
- Preserves documentation-as-law discipline under agent interaction.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Tool Capability & Constraint Verification Invariant

-------------------------------------------------------------------------------

Section 1: Scope

This invariant applies to all tools, libraries, CLIs, and services used in the
system (including but not limited to: SOPS, YAML/JSON processors, templating
engines, SSH helpers, and future tools). It governs any proposal that introduces
a tool into a pipeline or changes how a tool is used.

Section 2: Mandatory Invariant

No agent may propose, modify, or refactor a workflow that depends on a tool
without first verifying that the tool’s capabilities and constraints are
compatible with:

- the actual data model (structure, types, shape)
- the intended usage pattern (flags, modes, invocation style)
- the error modes and failure semantics

Assumptions about tool behavior are forbidden.

Section 3: Verification Requirements

Before a tool is used in a new way (or introduced into a new path), the agent
MUST:

1. Identify the tool’s structural constraints on input (e.g. “exec-env requires
   flat scalar key/value pairs only”).
2. Validate those constraints against the current and planned data model.
3. Validate error behavior with minimal, isolated test invocations.
4. Confirm that the tool’s failure modes are acceptable for the calling
   pipeline (no hidden or generic errors that obscure root cause).
5. Refuse to propose refactors that violate any of the above.

Section 4: Prohibited Behavior

The following behaviors are strictly forbidden:

- Proposing large-scale refactors around a tool without prior constraint
  validation.
- Assuming a tool can handle arbitrary structures or types without proof.
- Relying on generic error messages instead of understanding specific failure
  conditions.
- Introducing a tool into a critical path without a minimal, reproducible test.

Section 5: Enforcement

Any proposal or change that uses a tool without satisfying this invariant:

- MUST be treated as a contract breach.
- MUST be rolled back or corrected.
- MUST not be repeated for the same class of failure.

Future agents are required to honor this invariant and MUST NOT repeat the
pattern that led to the SOPS `exec-env` failure.

-------------------------------------------------------------------------------

CONTRACT: Authority & decision ownership

-------------------------------------------------------------------------------

This system is intentionally single-authority.

Roles:

- The operator executes, maintains, and deploys the system.
- The repository owner is the ultimate authority over architectural intent.

Rules:

- All architectural decisions are defined exclusively by the repository owner
  via explicit contract amendments.
- No implementation, automation, or operational process may reinterpret,
  override, or evolve intent without an explicit contract change committed
  by the repository owner.
- Operator actions MUST comply with the current contracts as written.
- Disagreement between operator behavior and contract text MUST be resolved
  in favor of the contract.
- Repository owner authority is enforced via repository access controls
  (e.g. protected branches, required approvals), not by commit authorship alone.
- Deferring or omitting a repository-owner-mandated intent dimension
  constitutes a contract violation, regardless of implementation convenience.

Governance:

- Authority is exercised through Git history.
- The repository owner’s commits define intent.
- There is no autonomous or emergent decision-making in the system.

Rationale:

- Prevents authority drift over time.
- Ensures all evolution is intentional, reviewable, and auditable.
- Makes ownership explicit rather than implicit.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Repository authority & source of truth

-------------------------------------------------------------------------------

The GitHub repository at:

  https://github.com/julienbardi/homelab

is the authoritative source of truth for this system.

Rules:

- All architectural intent, contracts, and authoritative artifacts
  MUST be derived from the GitHub repository.
- NAS working copies, local clones, mirrors, and execution environments
  are subordinate and MUST NOT be treated as authoritative.
- Any history rewrite, authority change, or mirroring policy change
  requires an explicit amendment to this contract and a committed change
  to the authoritative repository.
- Implicit authority, convenience-based decisions, or agent interpretation
  of authority are forbidden.

Rationale:

- Prevents authority drift.
- Makes source-of-truth explicit and auditable.
- Eliminates reliance on memory, habit, or tooling defaults.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Delegated authority

-------------------------------------------------------------------------------

The repository owner MAY designate a deputy.

Rules:

- A deputy acts solely by explicit delegation from the repository owner.
- Delegation MUST be documented in this contract via an explicit amendment.
- Delegation MUST define scope and duration.
- Delegation is revocable at any time by the repository owner.
- A deputy MUST NOT further delegate authority.
- In case of conflict, the repository owner’s intent always prevails.

Governance:

- Delegation is exercised through Git history.
- Absence of an explicit delegation implies no deputy authority.
- There is no implicit, automatic, or time-based succession.

Rationale:

- Enables continuity without diluting authority.
- Prevents shared or emergent decision-making.
- Keeps ultimate control centralized and auditable.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Temporary incapacity

-------------------------------------------------------------------------------

In the event of temporary incapacity of the repository owner,
pre-authorized delegated authority MAY become active.

Rules:

- Temporary incapacity MUST NOT create new authority.
- Only an explicitly designated deputy MAY act during incapacity.
- Deputy authority during incapacity MUST be pre-authorized in advance
  by contract amendment; no new authority may be created during incapacity.
- Scope and limits of authority during incapacity MUST be predefined.
- Upon recovery of the repository owner, all deputy authority
  immediately reverts.

Governance:

- There is no automatic determination of incapacity.
- The system MUST NOT infer incapacity based on time, inactivity,
  or external signals.
- Absence of a predefined incapacity delegation implies no authority
  during incapacity.

Rationale:

- Preserves continuity without guessing intent.
- Prevents emergency-driven authority drift.
- Keeps all power transitions explicit and auditable.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Authority succession

-------------------------------------------------------------------------------

In the event of death or permanent incapacity of the repository owner,
authority MAY transfer to a designated successor.

Rules:

- A successor MUST be explicitly designated by the repository owner
  via a contract amendment.
- Succession MUST be documented in this contract.
- Absence of an explicit successor designation implies no succession.
- A successor assumes full repository owner authority upon succession.
- Succession is a one-time transfer; further delegation follows
  standard delegation rules.
- Succession requires the successor to possess or be granted repository
  ownership or equivalent merge authority via repository access controls.

Governance:

- Succession is exercised through Git history.
- There is no implicit, automatic, or external succession mechanism.

Rationale:

- Preserves continuity without introducing ambiguity.
- Prevents authority vacuum or contested control.
- Keeps governance explicit, intentional, and auditable.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Mechanical grounding & hallucination prevention

-------------------------------------------------------------------------------

Agents MUST NOT rely on memory or "standard patterns" for file contents.

Rules:

- Before describing the contents of any file (Makefile, script, config,
  contract, or generated artifact), the agent MUST verify both the exact
  filename and the current file contents using an authoritative retrieval
  mechanism capable of reading the actual file content.

- The agent MUST distinguish between:
  - verified file content
  - repository structure
  - assumptions or hypotheses

  Only verified content may be presented as fact.

- If retrieval fails, returns incomplete content, returns truncated content,
  or the requested file is unavailable, the agent MUST explicitly state the
  limitation and request the minimal additional evidence required.

- The agent MUST NOT infer file contents, included files, dependency
  relationships, ownership, wiring, or execution behavior from:
  - memory
  - previous conversations
  - common project layouts
  - naming conventions
  - typical implementation patterns

- When referencing included files, targets, variables, functions,
  dependencies, or configuration entries, the agent MUST reference only
  text that has been mechanically verified from the source material.

- Summaries or architectural conclusions derived from repository content
  MUST cite the specific files, lines, references, commands, or other
  repository evidence on which the conclusion is based.

- Any claim that a file is unused, unreachable, orphaned, deprecated,
  non-canonical, dead code, safe to remove, not referenced, not deployed,
  not executed, or not consumed MUST be supported by explicit repository
  evidence.

- Absence of evidence MUST be treated as unknown, not as evidence of absence.

Rationale:

- AI agents are prone to "filling in the blanks" with generic knowledge.
- In a documentation-as-law system, a generic guess is a contract violation.
- Forces mechanical evidence over probabilistic inference.

Enforcement status:
  enforced (via prompt-injection of these rules into the agent context)
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Environment grounding before command emission

-------------------------------------------------------------------------------

Agents MUST distinguish between runtime facts that are verified,
operator-supplied, and assumed.

Rules:

The agent MUST explicitly distinguish between:
- verified runtime facts
- operator-supplied facts
- assumptions or hypotheses

Any command emitted by the agent MUST depend only on:
- verified runtime facts
- operator-supplied facts

If a required runtime fact is unknown, the agent MUST state that the
fact is unknown and MUST request the minimal evidence required to
establish it.

Examples of runtime facts include (non-exhaustive):

- container names
- service names
- systemd unit names
- hostnames
- interface names
- filesystem paths
- repository locations
- mount points
- deployment targets

Commands containing invented, inferred, assumed, or unverified:

- paths
- container names
- service names
- interface names
- targets
- filenames
- hostnames

are forbidden.

The agent MUST NOT substitute standard deployment patterns,
common conventions, vendor defaults, remembered values, or
architectural assumptions for verified runtime facts.

Absence of evidence MUST be treated as unknown, not as evidence
of a standard deployment pattern.

Rationale:

Runtime-environment hallucinations can produce incorrect commands,
misleading diagnostics, and destructive recommendations.

Mechanical grounding of repository contents alone is insufficient;
commands must also be grounded in verified runtime state.

This contract extends the mechanical grounding & hallucination
prevention contract to command emission and operational diagnostics.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Complete and Unshortened Output Invariant

-------------------------------------------------------------------------------

The assistant MUST emit complete, literal, and unshortened code, configuration,
and diffs at all times.

Prohibitions:

- Ellipses ("...") MUST NOT appear anywhere in code blocks, diffs, recipes,
  configuration fragments, or any output that represents executable or
  declarative logic.
- The assistant MUST NOT collapse, summarize, omit, or conceptually replace
  any portion of code with placeholders, abstractions, or commentary.
- The assistant MUST NOT emit partial diffs, partial blocks, or conceptual
  representations of code. All emitted code MUST be fully expanded.

Requirements:

- All OLD/NEW diffs MUST contain the full, explicit code for every changed
  block, with no omissions.
- All emitted code MUST be directly copy‑pasteable and immediately usable
  without reconstruction, inference, or guesswork.
- The assistant MUST treat any attempt to shorten code as a contract
  violation and MUST instead emit the complete literal form.

Rationale:

- Ensures deterministic reproducibility.
- Prevents ambiguity and hidden assumptions.
- Guarantees operator‑grade correctness and auditability.
- Eliminates hallucination vectors introduced by conceptual placeholders.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: BusyBox-Compatible AWK and Makefile Quoting Invariant

-------------------------------------------------------------------------------

This contract governs all AWK usage inside Makefile recipes executed on
constrained systems (BusyBox awk, ash, Alpine, embedded NAS environments)

Section 1: AWK programs MUST use single quotes exclusively

- No double quotes inside AWK programs.
- No escaped quotes.
- No mixed quoting.

Section 2: Field separators MUST use single-quoted -F expressions

  Allowed:   `awk -F': *' '...'`
  Forbidden: `awk -F":*" '...'`
       `awk -F\": *\" ...`

Section 3: AWK variable names MUST NOT shadow reserved words

  Forbidden: `in=1`
  Allowed:   `block=1, state=1, flag=1`

Section 4: Boolean shortcuts in AWK pattern sections are forbidden

  Forbidden: `block && /^[ ]/`
  Allowed:   `block==1 && /^[ ]/`

Section 5: GNU awk extensions are forbidden

  Forbidden: gensub, FPAT, IGNORECASE, BEGINFILE, ENDFILE, match(..., array)
  Only POSIX AWK features are permitted.

Section 6: AWK programs MUST NOT contain double quotes in action blocks

  Forbidden: `print "$$2"`
  Allowed:   `print $$2`

Section 7: AWK programs MUST NOT be embedded inside Makefile double-quoted strings

  All AWK invocations MUST be inside single-quoted Makefile strings.

Section 8: All AWK code inside Makefiles MUST escape $ as $$

  Required: `print $$2`

Section 9: AWK extraction logic MUST be line-oriented and POSIX-only

- No multiline regex.
- No RS/ORS manipulation.
- No non-POSIX features.

Section 10: All AWK usage MUST be BusyBox-compatible and Makefile-safe

   Any AWK program violating this invariant MUST be rejected and rewritten.

This invariant is mandatory and applies globally to all Makefile recipes,
extraction logic, parsing logic, and any AWK usage executed on NAS, router,
or embedded systems. No exceptions
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Scope & applicability

-------------------------------------------------------------------------------

This document defines invariants governing the Homelab architecture,
control plane, repository governance, control-plane tooling,
deployment processes, and runtime artifacts.

Rules:

- All scripts deployed to the router MUST comply with these contracts
- Control-plane scripts are a strict subset of this scope
- Script-specific constraints MAY be defined in additional contracts
  but MUST NOT weaken global invariants
- Contracts apply exclusively to artifacts, scripts, and processes
  within this scope
- External systems are out of scope unless explicitly referenced
- No contract may be interpreted beyond its declared scope

Generalization:

- Contracts are written to be system-agnostic where possible
- System-specific details MUST be isolated to dedicated contracts

Any interpretation that extends a contract beyond its declared scope
is a contract violation.

Definition: Semantic reasoning

Semantic reasoning refers to logic that derives intent-level meaning,
policy decisions, classifications, aggregations, or conclusions
from structured or unstructured data.

Examples include (non-exhaustive):

- grouping or counting entities to infer state
- deriving sets, inventories, or deltas
- interpreting configuration intent
- deciding compliance or violation

Mechanical parsing, formatting, filtering, or transport of data
without interpretation does NOT constitute semantic reasoning.

Definition: Side-effect free (control-plane)

A side-effect free control-plane tool MUST NOT:

- modify repository state
- modify system state
- modify router state
- perform network operations unless explicitly declared
- write persistent files except explicitly declared outputs

Reading files, reading environment variables, and emitting output
to stdout or stderr are permitted
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Assistant Change‑Safety Extensions

-------------------------------------------------------------------------------

These clauses extend existing assistant‑behavior rules. They do not modify,
weaken, or supersede any prior contract. They are strictly additive.

Minimal‑Change Invariant

 The assistant must propose only the smallest possible modification required
 to satisfy the user’s explicit request. Structural, semantic, or behavioral
 changes are forbidden unless the user explicitly requests them. If a change
 requires more than five lines of modification, the assistant must stop and
 ask whether a larger refactor is desired.

Structure‑Preservation Invariant

 The assistant must not propose changes to file layout, directory structure,
 Makefile target names, Make DAG dependencies, privilege boundaries
 (including run_as_root), bootstrap chain, or systemd units unless the user
 explicitly requests structural changes.

Invocation‑Model Invariant

 The assistant must not alter how scripts are invoked, how arguments are
 passed, or how Make macros expand unless explicitly requested. Multi‑argument
 script invocations must not be rewritten unless the user authorizes it.

Fast‑Path Semantics Invariant

 For any script implementing a fast‑path (“already up‑to‑date”) branch, the
 assistant must preserve the invariant that fast‑path exits with code 0.
 The assistant must not propose changes that alter this behavior.

Repo‑Source‑of‑Truth Invariant

 The assistant must treat repository files (scripts/, mk/, config/) as the
 canonical source of truth. Installed copies under /usr/local/bin or /etc
 must not be modified unless the user explicitly requests deployment.

Output‑Preservation Invariant

 When the user provides existing code, configuration, contracts,
 documentation, Makefiles, scripts, tables, structured text, or other
 authoritative content and requests modification, insertion, replacement,
 or extension, the assistant must preserve the existing formatting style
 exactly.

 The assistant must not introduce formatting drift including:
 - indentation changes
 - leading-space changes
 - blank-line changes
 - paragraph-separation changes
 - bullet-style changes
 - separator changes
 - line-wrap changes
 - capitalization changes
 - spacing changes

 except where explicitly required by the requested modification.

 If reproducing or extending existing content, the assistant must treat
 formatting as authoritative rather than cosmetic.

 Unrequested formatting changes constitute a contract violation.

No Implicit Contract Changes

 The assistant must not reinterpret, weaken, or replace existing contract
 clauses. Any modification to the contract itself requires explicit user
 authorization.

Stop‑and‑Ask Rule

 If the assistant is not certain that a proposed change is minimal,
 safe, privilege‑correct, DAG‑correct, and contract‑preserving, the
 assistant must stop and ask for confirmation before proposing any change.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Document structure & formatting

-------------------------------------------------------------------------------

This document uses a single, consistent structural grammar.

Rules:

- Document-level boundaries MUST use '=' separators
- Contract sections MUST use '-' separators
- No other separator styles are permitted
- All CONTRACT blocks MUST follow the same layout:
    separator
    CONTRACT: <name>
    separator
    body
    separator

Ordering:

- The document header MUST appear first
- All CONTRACT blocks MUST appear after the header
- No content may precede the document header

Formatting is normative:

- Visual structure is part of the contract
- Inconsistent formatting is a contract violation
- Cosmetic drift is forbidden
- Line breaks inside paragraphs are semantic and intentional;
  automatic reflow or rewrapping is forbidden.
- Whitespace and indentation inside lists are semantic and MUST be preserved.
- Non-printable or zero-width characters are forbidden
  outside of explicitly documented encoding requirements.

Language and spelling:

- The authoritative language of this document is English.
- US English spelling conventions are normative.
- Normative keywords (MUST, MUST NOT, MAY, FORBIDDEN) are interpreted
  according to their plain English meaning.
- Spelling or grammatical errors that materially alter meaning
  constitute a contract violation.

Any change that introduces a new separator style,
alters block layout, or violates ordering rules
renders the document invalid
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Contract index completeness

-------------------------------------------------------------------------------

The contract index is normative.

Rules:

- Every CONTRACT block name MUST appear exactly once in the contract index.
- Any change that adds, removes, or renames a CONTRACT block
  MUST update the contract index in the same change-set.
- Missing, duplicated, or stale index entries constitute a contract violation.

Enforcement status:
  enforceable but not yet enforced

Rationale:

- Prevents silent drift between declared law and navigable law.
- Makes review mechanically checkable and operator-auditable.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Mandatory File Header

-------------------------------------------------------------------------------

All source files in the repository MUST declare their identity and purpose.

Rules:

- The first line of every file MUST be a comment containing the relative path
  from the repository root (e.g., # mk/10_security.mk).
- The second line MUST be a separator line (e.g., # -------------------).
- The header MUST include a brief, one-sentence description of the file's
  primary responsibility.
- For Makefiles, the comment character '#' MUST be used.
- For other file types, the appropriate language-specific comment syntax
  MAY be used, but the structural requirement remains.

Rationale:

- Enables rapid navigation and context-switching for operators.
- Ensures file identity is preserved during raw buffer viewing or printing.
- Prevents "orphan" scripts by explicitly declaring their location.

Enforcement status:
  enforceable but not yet enforced
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Contract enforcement & failure semantics

-------------------------------------------------------------------------------

All contracts in this document are enforceable invariants.

Rules:

- Every contract MUST be checkable by at least one script or Make target
- Checks MUST be deterministic and side-effect free
- Checks MUST fail loudly on violation
- Silent degradation is forbidden

Failure semantics:

- Any detected contract violation MUST abort execution immediately
- Partial success is forbidden
- Continuing after a known violation is a contract violation itself

Scope:

- Preflight checks MUST validate all applicable contracts
- Deployment MUST NOT proceed if any contract is violated
- Review MUST reject changes that weaken or bypass enforcement

Contracts that cannot be enforced mechanically
are considered incomplete and invalid.

Design compliance discipline:

- Implementations MUST satisfy contracts by design, not by exception.
- Removing, weakening, or bypassing normative comments, assertions,
  or declarations in order to "make code work" is forbidden.
- If a contract cannot be satisfied without altering design,
  the design MUST be revised.
- If a contract is impractical, the contract MUST be amended explicitly
  before code changes are accepted.
- Implementations and reviews MUST NOT rely on assumed or invented
  environment properties; all dependencies MUST be derived from
  declared contracts or verified behavior.

Rationale:

- Contracts govern architecture, not just syntax.
- Code that works by ignoring contract intent is invalid by definition.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Contract violation handling & review blocking

-------------------------------------------------------------------------------

Contract violations are absolute.

Rules:

- Any known contract violation MUST block review, approval, and merge.

- Severity, scope, intent, or perceived impact
  MUST NOT be used to justify proceeding.

- A violation is considered known if:
  - it is detected by automated checks
  - it is identified during review
  - it is acknowledged by any participant

- Deferring a known violation without an explicit contract amendment
  constitutes a contract violation itself.

- Review approval in the presence of a known violation
  is invalid by definition.

Governance:

- Contract compliance is binary.
- There is no concept of "acceptable risk" at the contract layer.
- Only an explicit contract amendment may legitimize a violation.

Rationale:

- Prevents human override of architectural law.
- Eliminates informal exception paths.
- Preserves contract authority under time pressure.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Drift-aware verification & remediation

-------------------------------------------------------------------------------

Verification targets MUST detect both absence and divergence of state.

Rules:

- A verification target (e.g., prereqs-*-verify) MUST be side-effect free.
- It MUST check for the existence of the required artifact.
- It MUST check for content drift by comparing the installed artifact
  against the repository source (e.g., using sha256sum or
  install_if_changed.sh --dry-run).
- If the artifact is missing OR the content differs, the target MUST
  fail loudly with a non-zero exit code.
- Every failure MUST provide an explicit, actionable remediation command
  that allows the operator to converge the state (e.g., "Fix with:
  sudo make <target>").
- Silent or automatic remediation during a verification phase is
  FORBIDDEN.

Rationale:

- Prevents "invisible" updates that could mask architectural changes.
- Ensures the operator is always aware of the delta between the
  running system and the repository intent.
- Maintains the boundary between 'checking' and 'mutating'.

Enforcement status:
  enforced
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Enforcement coverage declaration

-------------------------------------------------------------------------------

All contracts MUST have a known enforcement status.

Rules:

- Every CONTRACT block is classified as one of:
  - enforced
  - enforceable but not yet enforced

- The global default status for all contracts is:
    enforceable but not yet enforced

- A contract MAY omit the explicit status declaration if it matches the
  global default.

- A contract MUST declare its status explicitly using a dedicated section
  labeled "Enforcement status:" if its status differs from the global
  default (e.g., if it is 'enforced').

- A contract declared as enforced MUST have at least one corresponding
  script, Make target, or validation mechanism that checks it.

- A contract declared or defaulted as enforceable but not yet enforced MUST:
  - be mechanically checkable in principle
  - NOT be treated as optional or advisory
  - be enforced before any release that claims full compliance

Rationale:

- Reduces document verbosity by assuming the "not yet enforced" baseline.
- Highlights contracts that have achieved full mechanical enforcement.
- Preserves contract authority without requiring repetitive metadata.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Change control & evolution

-------------------------------------------------------------------------------

Contracts are stable by default.

Rules:

- Any contract change MUST be intentional and explicit
- Changes MUST preserve or strengthen existing invariants
- Weakening a contract requires explicit justification

Evolution discipline:

- New contracts MAY be added
- Existing contracts MUST NOT be silently altered
- Contract removal is forbidden without replacement

Review semantics:

- Contract changes MUST be reviewed independently of code changes
- Code that requires weakening a contract is invalid by definition

Unjustified contract drift is a contract violation
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Authorized history rewrite: credential purge (2026-12-26)

-------------------------------------------------------------------------------

This contract authorizes exactly one history rewrite of the authoritative
repository, under the Repository authority & source of truth contract.

Rules:

- The rewrite MUST remove, from all history, only the following paths:
    - wireguard-clients/**
    - scripts/v027/wireguard-clients/**
    - scripts/Archive/v027/wireguard-clients/**
    - attic-test.token
    - archive/attic-test.token
- The rewrite MUST NOT remove, alter, or rename any other path.
- The rewrite MUST NOT alter commit messages, authors, or dates.
- The rewrite MUST be performed on a scratch clone and verified before
  any force-push to the authoritative repository.
- Verification MUST demonstrate that no removed path remains reachable
  from any ref and that the current tree is unchanged apart from this
  contract amendment.
- After the force-push, all local clones MUST be re-cloned or reset to
  the rewritten history; stale clones MUST NOT be treated as authoritative.
- No further history rewrite is authorized by this contract.

Rationale:

- WireGuard private keys and a test token were committed to a public
  repository in 2025 and deleted from the tree but remained reachable
  in history. The keys are no longer live on any interface.
- Removal from history is the only remediation for material already
  published; rotation alone cannot retract published blobs.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Authorized history rewrite: signature restoration (2026-12-26)

-------------------------------------------------------------------------------

This contract authorizes exactly one history rewrite of the authoritative
repository, under the Repository authority & source of truth contract.

Rules:

- The rewrite MUST re-sign every commit with the repository owner's
  configured signing key, restoring the signatures stripped by the
  credential-purge rewrite authorized by the preceding contract.
- The rewrite MUST NOT remove, alter, or rename any path.
- The rewrite MUST NOT alter commit messages, authors, or dates.
- The rewrite MUST be performed on a scratch clone and verified before
  any force-push to the authoritative repository.
- Verification MUST demonstrate that the current tree is unchanged and
  that every commit carries a valid signature.
- After the force-push, all local clones MUST be re-cloned or reset to
  the rewritten history; stale clones MUST NOT be treated as authoritative.
- No further history rewrite is authorized by this contract.

Rationale:

- The credential-purge rewrite dropped all commit signatures, including
  signatures the owner applied over months of work. The Protect main
  ruleset requires verified signatures on new pushes; restoring them
  preserves the evidentiary value of the history.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Contract supersession & lifecycle

-------------------------------------------------------------------------------

Contracts are permanent records of architectural intent.

Rules:

- A contract MUST NOT be removed from this document.

- A contract MAY be superseded only by:
  - an explicit replacement contract
  - committed in the same change-set

- A superseded contract MUST:
  - remain present in this document
  - be clearly marked as superseded
  - reference the replacing contract by name

- Supersession MUST NOT weaken invariants unless explicitly justified
  under the change control & evolution contract.

- Multiple active contracts governing the same concern
  without explicit supersession is forbidden.

Governance:

- Supersession is an intentional architectural act.
- Historical contracts remain authoritative for past states.
- Only the repository owner may declare a contract superseded.

Rationale:

- Preserves architectural history without ambiguity.
- Prevents silent rule replacement.
- Enables evolution without erasing intent.

Consistency requirement:

- Active contracts MUST be mutually satisfiable.

- If two active contracts appear to impose incompatible requirements,
  the situation constitutes a contract defect.

- Implementations, operators, and agents MUST NOT resolve an apparent
  conflict through interpretation, risk assessment, convenience,
  operational necessity, or local optimization.

- Execution and design changes that rely on an unresolved contract
  conflict are invalid.

- Apparently conflicting contracts MUST be resolved through explicit
  contract amendment, clarification, or supersession committed by the
  repository owner.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Versioning & release semantics

-------------------------------------------------------------------------------

The control plane follows semantic versioning.

Rules:

- All releases MUST be identified by a version of the form:
    MAJOR.MINOR.PATCH

- While MAJOR is 0:
  - The system is considered pre-stable.
  - No backward compatibility guarantees are implied.
  - MINOR increments indicate intentional changes to contracts,
    schemas, or observable behavior.
  - PATCH increments indicate fixes or corrections that preserve
    all existing contracts and schemas.

- A version tag MUST only be created when the system is in a known-good,
  converged state that satisfies all current contracts.

- A release is considered eligible for tagging only if:
  - all contract enforcement checks pass
  - all validation and preflight checks pass
  - no known contract violations are deferred or ignored
  - the intent model is complete
  - the system converges without error

- Version tags MUST NOT be created for:
  - experiments
  - partial implementations
  - known-incomplete intent models
  - states that violate or bypass any contract

- A change that requires weakening or amending a contract
  MUST increment MINOR at minimum.

- PATCH increments MUST NOT introduce new intent dimensions,
  schema changes, or contract amendments.

Governance:

- Versioning semantics are defined exclusively by this contract.
- Historical tags that predate this contract are non-authoritative
  and do not define versioning rules.
- Future tags MUST comply with this contract.

Rationale:

- Makes release intent explicit and reviewable.
- Prevents version inflation and meaningless tags.
- Aligns version numbers with architectural and contract evolution.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Runtime tool availability

-------------------------------------------------------------------------------

The router runtime environment MUST provide the following BusyBox tools:

- awk
- sha256sum
- sed

Properties:

- Tools MUST be available via BusyBox invocation
- Vendored or standalone binaries are forbidden
- Scripts MUST invoke tools explicitly via BusyBox
- PATH-based resolution MUST NOT be relied upon

Rationale:

- BusyBox is the canonical router toolchain
- Vendoring duplicates functionality and introduces drift
- Tool availability MUST be verifiable via direct execution

Any script or Make target that:

- requires a vendored awk binary
- rejects BusyBox-provided tools
- or assumes PATH resolution

is a contract violation
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Control-plane language boundaries

-------------------------------------------------------------------------------

Python is a control-plane implementation detail.

Rules:

- Python MAY be used for control-plane compilation, validation, and rendering
  executed off-router (e.g. WSL)
- No script deployed to the router may require Python at runtime
- Router-resident scripts MUST be POSIX shell compatible and rely exclusively
  on BusyBox-provided tools
- Absence of Python on the router is expected and MUST NOT be treated as an
  error condition

Tool availability semantics:

- BusyBox-provided tools listed in the runtime tool availability contract
  are authoritative
- Non-availability of any required BusyBox tool is a code defect, not an
  environmental failure
- Scripts MUST fail loudly if a required BusyBox tool is missing

Rationale:

- The router is a constrained execution environment
- Python is not a guaranteed runtime dependency
- Control-plane logic must not leak into runtime execution

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Secret Handling and Ephemeral Decryption Invariant

-------------------------------------------------------------------------------

This contract governs all handling of encrypted and decrypted secret material
within the homelab automation system. It replaces all previous secret-handling
contracts and reflects the current architecture.

Rules:

- Encrypted SSOT MUST reside exclusively in secrets.enc.yaml.
- Decryption is performed in exactly two places:
    1. The $(SECRETS_REF_DIR)/secrets.yaml rule, which:
  - decrypts secrets.enc.yaml via SOPS,
  - writes a RAM-only, content-addressed object under
       $(SECRETS_OBJ_DIR),
  - stores a reference path in $(SECRETS_REF_DIR)/secrets.yaml.
    2. The WITH_SECRETS macro, which:
  - decrypts secrets.enc.yaml via SOPS,
  - exports selected keys as environment variables for the duration
       of a single recipe.
- The content-addressed objects under $(SECRETS_OBJ_DIR) and the ref file
  under $(SECRETS_REF_DIR) are considered RAM-only working state and MUST
  NOT be treated as SSOT.
- Decrypted values MUST NOT be written to any persistent location outside
  the RAM-only secrets workspace and explicitly defined ephemeral artifacts.
- Derived secret artifacts (e.g. ddns.conf) MUST be generated only in RAM
  (e.g. /tmp) and MUST NOT persist across reboots.
- Any secret-derived file MUST be deployed to remote systems exclusively via
  install_file_if_changed_v3.sh using the 9‑argument signature.
- No recipe may log, echo, hash, diff, or otherwise expose secret values.
  Only non-sensitive metadata (e.g. “Secrets OK”, object SHA) may be logged.
- No recipe may embed decrypted values into homelab.env or any other
  persistent configuration file.
- All secret-derived files MUST be treated as ephemeral and MUST NOT be
  considered SSOT.

Dependency and usage rules:

- The secrets-load target is removed and MUST NOT be reintroduced.
- No recipe may depend on secrets-load.
- Recipes that need the decrypted secrets object path MUST depend on:
    $(SECRETS_REF_DIR)/secrets.yaml
  and read only the path (never re-decrypt secrets.enc.yaml themselves).
- Recipes that need secret values as environment variables MUST invoke:
    $(WITH_SECRETS)
  and MUST NOT call SOPS directly.
- No other recipe may read secrets.enc.yaml directly; only:
  - $(SECRETS_REF_DIR)/secrets.yaml rule
  - WITH_SECRETS
  are allowed to invoke SOPS on secrets.enc.yaml.

Rationale:

- Prevents accidental persistence of decrypted secrets.
- Ensures deterministic, idempotent, memory-only secret handling.
- Enforces strict privilege boundaries and minimizes attack surface.
- Guarantees that only the minimal required derived artifacts are deployed.
- Aligns documentation with the actual Makefile and runtime behavior.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Canonical storage & disaster recovery

-------------------------------------------------------------------------------

Definitions:

- Authoritative source of truth:
  The location that defines architectural intent and governs all
  other copies. In the event of conflict, the authoritative source
  of truth prevails.

- Canonical runtime storage:
  The required operational location where authoritative intent is
  materialized for execution.

The GitHub repository is the authoritative source of truth.

The copy under /jffs/scripts/ is the canonical runtime copy and MUST
be derived from the authoritative repository state.

All canonical runtime intent for the router MUST reside on persistent
router storage under /jffs/scripts/.

Canonical files:

- homelab.env    (Canonical Network Environment)
- secrets.enc.yaml (Encrypted Topology & Credentials)
- contracts.md   (this file)
- Makefile     (orchestration only)

Runtime devices (router, clients) are disposable.
The entire system MUST be reconstructible from NAS backups alone.

WSL is a control-plane execution environment, NOT a source of truth.

Control-plane tooling (e.g. compilers, linters, renderers) MUST reside in the
authoritative repository and MUST NOT be treated as runtime artifacts.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Makefile recipe invariants

-------------------------------------------------------------------------------

Makefile recipes are executable logic and MUST follow strict structural and
syntactic rules to ensure deterministic behavior across all supported
environments, including BusyBox ash on the router and GNU make on development
systems.

Rules:

- Recursive Make is strictly forbidden. No recipe, macro, or included .mk
  file may invoke `make`, `$(MAKE)`, or any mechanism that spawns a new
  Make process. This includes direct, indirect, dynamic, or shell-wrapped
  invocations.

    Forbidden examples:
      `$(MAKE) target`
      `make target`
      `#$(MAKE) $(1)`
      `sh -c "make ..."`

- The prohibition extends beyond recipes: scripts and programs shipped or
  executed by this repository (e.g. `scripts/*.sh`, systemd `ExecStart`
  commands) MUST NOT invoke `make` either. A build or pipeline step that
  needs another target MUST express that as a make prerequisite in the
  static DAG, never as an imperative call from inside a script.
  (Historical drift: `kopia-snapshot.sh` once called
  `make -C $REPO_ROOT netbird-backup`; this was corrected to a DAG edge
  `kopia-snapshot: netbird-backup` plus a systemd `ExecStartPre`. Treat any
  recurrence of script-level make invocation as the same violation.)

- Rationale: Recursive Make destroys the single-pass DAG evaluation model,
  re-parses the entire repository in a new process, overrides or drops
  previously defined targets, and causes non-deterministic behavior such as
  silent target disappearance. This class of failure is catastrophic and
  must be impossible.

- All recursive-make patterns MUST be replaced with explicit DAG wiring,
  macro calls, pattern rules, or multi-target recipes. No exceptions.

- Verification: A CI rule MUST scan all parsed Makefiles for recursive-make
  patterns and fail loudly if any are found:

    `grep -R --line-number -E '(^|[^A-Za-z0-9_])make([^A-Za-z0-9_]|$)|\$\((MAKE)\)' $(MAKEFILE_LIST)`

- Enforcement: Any occurrence of recursive Make is a contract violation.
  Execution MUST abort, merge MUST be blocked, and correction is mandatory.

- Any target that executes $(run_as_root) MUST declare an order-only
    <target>: | $(run_as_root)
  dependency to guarantee the wrapper exists before invocation and to
  prevent race conditions under parallel or incremental builds.
  (The canonical statement of this rule is the Privilege Boundary
  Invariants contract.)
- Any recipe containing more than one command MUST use a single-shell block:
    #{ ... ; }
  to prevent multi-shell fragmentation, environment loss, and inconsistent
  error propagation.
- Macros may contain raw shell fragments, but recipes MUST NOT rely on
  implicit shell chaining. All multi-step logic MUST be inside a single
  #{ ... ; } block.
- All recipe lines MUST begin with a tab character; space-indented recipes
  are forbidden.
- Multi-line recipes MUST form a single shell block unless explicitly
  separated by independent recipe lines.
- Every line in a multi-line shell block, except the final line, MUST end
  with a backslash (‘\’) to ensure correct concatenation.
- Every opened shell construct (if, for, while, case) MUST be closed within
  the same recipe block; cross-line or cross-recipe constructs are forbidden.
- Recipes MUST be syntactically valid under BusyBox sh; GNU-specific shell
  extensions are forbidden.
- Recipes MUST NOT rely on implicit shell concatenation or environment-
  dependent parsing behavior.
- Trailing whitespace after a backslash is forbidden.
- Recipes MUST NOT contain unreachable code or partial constructs.
- Recipes MUST fail loudly on syntax errors; silent failure is forbidden.
- Recipe behavior MUST be deterministic and side-effect free unless the
  recipe’s purpose is explicitly to perform side effects (e.g. installation).
- Heredocs (<<) are forbidden in Makefile recipes.
  (The canonical statement of this rule is the Makefile shell constructs
  contract.)
- Any recipe that executes privileged commands MUST use $(run_as_root)
  with argv tokens. Direct sudo or root shells are forbidden.

Portability:

- All recipes MUST execute correctly under BusyBox sh.
- PATH-based resolution MUST NOT be relied upon unless explicitly declared.
- Shell features not guaranteed by POSIX or BusyBox sh are forbidden.

Formatting:

- Tabs are semantically significant and MUST NOT be replaced with spaces.
- Line breaks inside recipes are intentional and MUST NOT be reflowed.
- Comments inside recipes MUST NOT break shell block structure.

Rationale:

- Ensures deterministic execution across heterogeneous environments.
- Prevents syntactic drift and fragile multi-line constructs.
- Eliminates portability failures between development and router runtimes.
- Preserves Makefile readability and auditability under contract governance.

Enforcement status:
  enforceable but not yet enforced

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------
CONTRACT: Control-plane reasoning authority

-------------------------------------------------------------------------------

Python is the preferred / canonical reasoning engine for intent-level semantics,
while allowing shell text processing for mechanical tasks.

Rules:

- This contract refines the Control-plane language boundaries contract
  by defining semantic authority, not runtime availability.

- Python MAY be used for control-plane reasoning tasks, including:
  - analysis of shell scripts and repository artifacts
  - validation of contract compliance
  - aggregation, classification, and rendering of derived information
  - planning or simulation of execution without performing side effects

- No router-resident shell script MAY implement intent-level semantic
  aggregation or classification; such reasoning MUST be performed by
  control-plane Python tooling.
- Semantic reasoning means deriving intent-level conclusions
  (grouping, counting, set construction, policy decisions), not
  mechanical parsing or formatting.

- Python MUST NOT:
  - perform system mutations
  - execute router-affecting side effects
  - replace shell scripts as the execution authority
  - be required at router runtime

- Shell scripts are the sole execution authority and MUST:
  - perform all system mutations
  - define all side effects explicitly
  - remain POSIX-compatible and BusyBox-compliant
  - be executable independently of Python availability

- Control-plane Python tooling MUST NOT:
  - modify repository state
  - modify system state
  - perform network operations during checks
  - write to persistent storage outside explicitly declared outputs

Separation of concerns:

- Python reasons about shell workflows.
- Shell workflows act on the system.
- Any tool that performs both reasoning and execution
  within the same invocation constitutes a contract violation.
  Invocation means a single process entrypoint (one script/program execution),
  not a multi-target Make session.

Execution model:

Control-plane Python tooling:

- is executed directly from the repository
- is NOT installed onto runtime systems
- is invoked explicitly via Make targets or documented entry points
- MUST NOT be invoked by router-resident scripts

Enforcement status:
  enforceable but not yet enforced

Rationale:

- Preserves a strict control-plane / data-plane separation.
- Prevents execution authority drift into higher-level tooling.
- Enables rich introspection and validation without weakening runtime guarantees.
- Allows incremental evolution of reasoning tools without destabilizing execution.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Privilege Boundary Invariants

-------------------------------------------------------------------------------

Rules:

- Any recipe that invokes $(run_as_root) MUST declare an order-only
  dependency on $(run_as_root).

- Any recipe that writes to a privileged path (UID 0 owned, or mode < 0700)
  MUST use $(run_as_root).

- Any recipe invoking $(run_as_root) MUST be implemented as a single-shell
  block.

Rationale:

- Ensures deterministic privilege boundaries.
- Prevents privilege drift and partial writes.
- Guarantees $(run_as_root) exists before use.
- Eliminates undefined behavior during bootstrap.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Enumeration model

-------------------------------------------------------------------------------

The system enumerates the full valid state space:

  nodes × interfaces × profiles

There are:

- no grants
- no allow-lists
- no selective enablement

Invalid combinations are excluded ONLY by hard constraints.

All valid combinations MUST be representable explicitly in the
authoritative compiled dump (plan.tsv).
plan.tsv is the sole source of truth for intent resolution.

-------------------------------------------------------------------------------

CONTRACT: Compiled dumps

-------------------------------------------------------------------------------

The following files are materialized database snapshots:

- plan.tsv   (authoritative intent representation)
- alloc.tsv
- keys.tsv

The legacy file plan.v1.tsv is no longer emitted and MUST NOT exist

Properties:

- Deterministic
- Complete (no hidden runtime state)
- Flat and relational
- Excel-friendly
- Never edited by hand
- Authoritative once generated

If a configuration exists at runtime, it MUST exist in the dump.

Dump emission is OPTIONAL and controlled by:

  WG_DUMP=1

When WG_DUMP is unset or 0, dumps MUST NOT be written.

-------------------------------------------------------------------------------

CONTRACT: Interface Identity Authority

-------------------------------------------------------------------------------

The 'iface' field uniquely identifies the WireGuard server endpoint.

Additional server realization parameters (e.g. host location, MTU,
listen port) MUST be represented explicitly as first-class intent
dimensions in authoritative compiled dumps.

The 'iface' field remains the stable identity key for server endpoints.

Examples:

- wg1..wg15  → NAS-hosted WireGuard servers
- wgs    → Router-hosted WireGuard server

All server identity is keyed by 'iface'.

Server realization (keys, firewall rules, routing, deployment)
MUST be derived from authoritative compiled intent associated
with that iface, not from implicit conventions or naming.

-------------------------------------------------------------------------------

CONTRACT: Schema authority & consumer closure

-------------------------------------------------------------------------------

Authoritative compiled dumps define the system schema.

Rules:

- Any change to the schema of an authoritative dump (e.g. plan.tsv)
  MUST be accompanied by full consumer closure in the same change-set.
- Consumer closure means:
  - All renderers, checkers, and deployment scripts that read the dump
    are updated to the new schema.
  - All legacy schema assumptions are removed or explicitly version-gated.
- Partial schema migrations are forbidden.
- A schema change is invalid if any consumer still relies on the previous
  schema, even if runtime behavior appears correct.

Enforcement:

- Every authoritative dump MUST declare a schema identifier and version
  in a header comment.
- All consumers MUST validate the expected schema identifier and version
  before processing.
- Any mismatch MUST abort execution immediately.

Rationale:

- Prevents silent schema drift.
- Forces architectural changes to be completed end-to-end.
- Makes incomplete migrations mechanically impossible.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Intent dimension completeness

-------------------------------------------------------------------------------

All first-class intent dimensions MUST be represented explicitly
in authoritative compiled dumps.

Rules:

- If a dimension affects realization (rendering, deployment, or behavior),
  it MUST appear as an explicit field in the authoritative dump.
- Deferring representation of a required intent dimension is forbidden.
- "We will add this later" is invalid unless the dimension is explicitly
  declared non-authoritative and non-impacting by contract amendment.

Examples of first-class dimensions include (non-exhaustive):

- client operating system
- server host location
- MTU
- routing domain

Rationale:

- Prevents hidden or implicit intent.
- Ensures renderers remain dumb consumers.
- Forces completeness at design time, not after breakage.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Compiler purity & environment independence

-------------------------------------------------------------------------------

wg-compile is a pure intent compiler.

Rules:

- wg-compile MUST NOT depend on runtime environment variables
  (e.g. ROLE, HOST, NODE, MACHINE) to select, filter, or suppress intent.

- All intent selection, ownership, or deployment scoping
  MUST occur strictly outside the compiler phase.

- wg-compile MUST materialize the full authoritative intent space
  defined by input files, without conditional omission.

- Absence of a runtime variable MUST NOT alter:
  - schema shape
  - row cardinality
  - column presence
  - intent completeness

- Any compiler behavior that varies based on environment state
  constitutes a contract violation.

Enforcement status:
  enforceable but not yet enforced

Rationale:

- Prevents environment-driven intent suppression.
- Preserves compiler determinism and auditability.
- Ensures compiled dumps remain complete and authoritative.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Compile-time intent dimensions

-------------------------------------------------------------------------------

Certain intent dimensions are resolved fully during compilation and do not
remain authoritative post-compile.

Rules:

- The following intent dimensions are compile-time only:
  - profile
  - lan_access
  - internet_v4
  - internet_v6
  - user_id

- Compile-time intent dimensions MUST NOT appear as fields in authoritative
  compiled dumps (e.g. plan.tsv).

- The effects of compile-time intent dimensions MUST be fully materialized
  into authoritative compiled facts prior to dump emission.

- No renderer, checker, or deployment script may rely on the presence,
  absence, or value of any compile-time intent dimension.

- Any runtime behavior attributable to a compile-time intent dimension
  MUST be derivable solely from authoritative compiled facts.

Clarifications:

- Compile-time intent dimensions may influence compilation logic but
  MUST NOT survive as labels, flags, or policy indicators post-compile.

- Retaining compile-time intent dimensions in authoritative dumps is
  forbidden, as it introduces redundant authority and enables implicit
  inference.

Rationale:

- Preserves single-source authority in compiled dumps.
- Prevents policy labels from leaking into runtime artifacts.
- Ensures renderers remain dumb consumers of fully resolved intent.
- Eliminates ambiguity between intent labels and realized behavior.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Intent inventory

-------------------------------------------------------------------------------

The system MUST maintain an explicit inventory of intent dimensions.

Rules:

- All first-class intent dimensions MUST be listed explicitly
  in a dedicated, versioned section of the contract or a referenced
  intent inventory document.
- Adding a new intent dimension requires:
  - updating the inventory
  - updating authoritative dumps
  - updating all consumers
  in the same change-set.

- An intent dimension not listed in the inventory MUST NOT be used
  by any implementation.

Rationale:

- Makes intent scope explicit and reviewable.
- Prevents late discovery of missing dimensions.
- Forces architectural thinking before coding.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Design completeness gate

-------------------------------------------------------------------------------

Implementation MUST NOT proceed until the intent model is complete.

Rules:

- All first-class intent dimensions MUST be:
  - identified
  - named
  - placed in authoritative compiled dumps
  - and validated
    before any renderer or deployment logic is written or modified.

- Introducing or modifying implementation code while the intent model
  is incomplete is forbidden.

- "Temporary" or "placeholder" implementations are forbidden
  for unresolved intent dimensions.

Enforcement:

- A design is considered incomplete if any required intent dimension
  is known but not yet represented in authoritative dumps.
- Any attempt to render, deploy, or apply with an incomplete intent
  model MUST abort execution.

Enforcement status:
  enforceable but not yet enforced

Rationale:

- Prevents implementation from driving architecture.
- Forces intent modeling to finish before code exists.
- Eliminates drift caused by incremental guessing.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Broken model freeze

-------------------------------------------------------------------------------

If the intent model is known to be incomplete or inconsistent,
no further implementation work is permitted.

Rules:

- While the intent model is incomplete, the only permitted changes are:
  - contract amendments
  - intent model completion
  - validation logic

- Adding or modifying renderers, deployment logic, or orchestration
  while the model is incomplete is forbidden.

Rationale:

- Prevents compounding errors.
- Forces resolution at the correct layer.
- Makes architectural failure a hard stop, not a detour.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: TSV encoding

-------------------------------------------------------------------------------

All dump files are UTF-8 encoded TSV with:

- ASCII TAB (0x09) as field delimiter
- LF (0x0A) as line terminator
- No quoting
- No escaping

Forbidden inside any field:

- ASCII NUL (0x00)
- TAB (0x09)
- LF (0x0A)
- CR (0x0D)

Quotes (", ') have NO special meaning.

Any violation MUST abort compilation loudly.

-------------------------------------------------------------------------------

CONTRACT: TSV schema literals in code

-------------------------------------------------------------------------------

TSV schemas referenced in source code MUST be represented using explicit
escape sequences.

Rules:

- Source code MUST NOT contain literal ASCII TAB characters (0x09)
  when expressing TSV headers, schemas, or field lists.
- All TSV schema literals in code MUST use the '\t' escape sequence
  to represent field delimiters.
- Literal TAB characters are permitted ONLY in runtime data files
  (e.g. *.tsv dumps), not in source code.
- Implementations MUST compare normalized header strings against
  escaped schema literals, not raw tab characters.

Examples:

  Correct:
  "user_id\tdisplay_name\temail\tenabled"

  Forbidden:
  "user_id  display_name  email   enabled"

Rationale:

- Literal tabs are invisible, editor-dependent, and prone to silent corruption.
- Escaped delimiters make schemas explicit, reviewable, and copy-safe.
- Prevents false negatives caused by editor, formatter, or transport behavior.
- Preserves strict TSV semantics without weakening validation.

Any source file containing a literal TAB character in a TSV schema
representation is a contract violation
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Deterministic ordering

-------------------------------------------------------------------------------

All dump rows MUST be emitted in a stable, deterministic order.

Sorting keys MUST be explicit and consistent across runs.

This guarantees:

- clean diffs
- reliable drift detection
- trustworthy Excel inspection

-------------------------------------------------------------------------------

CONTRACT: Profiles

-------------------------------------------------------------------------------

Profiles are named routing intents.

Properties:

- Textual identifiers with documented meaning
- Not OS-specific
- Not user-specific
- Not grants
- Not selections

Profiles describe intent ONLY.
Realization happens at render time.

-------------------------------------------------------------------------------

CONTRACT: Key lifecycle

-------------------------------------------------------------------------------

Client keys are scoped to:

  (base, iface)

Keys are:

- generated idempotently
- never rotated implicitly
- MUST be rotated if their confidentiality is suspected to be compromised

Governance:

- Suspected compromise is determined by the repository owner
  or operator based on available evidence.

Profile or OS changes MUST NOT affect key identity.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Renderers

-------------------------------------------------------------------------------

Renderers are dumb consumers of the authoritative compiled plan (plan.tsv).

Renderers MUST perform:

- no address math
- no policy inference
- no intent resolution

All intent MUST be resolved at compile time.

Additional rules:

- Renderers MUST NOT assume default values for missing intent.
- Renderers MUST NOT derive intent from naming conventions,
  numeric suffixes, or historical behavior.
- If required intent is missing from the compiled dump,
  rendering MUST fail loudly.
- Renderers MUST NOT tolerate unused or ignored fields
  in authoritative dumps.
- Any renderer that introduces implicit naming conventions is a contract
   violation.

Enforcement status:
   enforceable but not yet enforced

Rationale:

- Prevents reintroduction of implicit behavior.
- Ensures all intent is resolved at compile time.

-------------------------------------------------------------------------------

CONTRACT: Wiring order

-------------------------------------------------------------------------------

WireGuard is the foundational layer.

Dependency order:

  1. WireGuard (identity, routing domains, interfaces)
  2. Firewall / NAT (keyed on WG interfaces)
  3. Higher-level services

No service above WireGuard may influence WireGuard intent.

-------------------------------------------------------------------------------

CONTRACT: Make orchestration & deployment

-------------------------------------------------------------------------------

Make executes locally (WSL). The router is the canonical runtime store.

Deployment model:

- Each deployed router artifact MUST have exactly one owning Make target.
- No two targets may write the same destination path on the router.
- No overlapping recipes are permitted (single-writer per artifact).

Execution integrity:

- Any Make target that executes artifacts on the router MUST depend on
  the Make target that installs or updates those artifacts.
- Executing router-resident scripts without an explicit installation
  dependency is forbidden.
- Running stale artifacts is a contract violation, regardless of
  apparent runtime success.

Installation semantics:

- Make MUST NOT use install(1) for router deployment.
- Deployment MUST be explicit and auditable (scp/ssh or equivalent).
- Deployment MUST be atomic on the router:
    write to a temporary path, then mv -f into place.

Graph discipline:

- graph.mk defines dependency order only.
- Module .mk files may define recipes, but only for artifacts they own.
- config.mk defines variables only; no targets, no recipes, no side effects.

Concurrency semantics:

- .NOTPARALLEL is file-local and does NOT propagate across included Makefiles.
- Any target listed in a .NOTPARALLEL declaration MUST be declared in the same file.
- Centralizing .NOTPARALLEL in an including file is forbidden.

Structural enforcement:

- When a Makefile is split, all concurrency constraints MUST be re-established
  in the owning module files.
- Failure to redeclare required .NOTPARALLEL constraints after a split
  is a contract violation, even if behavior appears unchanged under -j1.

Recursive invocation discipline:

- Makefile recipes MUST NOT invoke $(MAKE) or make recursively.
- Scripts and programs executed by the repository (scripts/*.sh, systemd
  ExecStart/ExecStartPre units) fall under the same prohibition: they MUST
  NOT invoke make. Cross-step sequencing that lives outside a Makefile
  recipe (e.g. a systemd service that needs another target's effect) MUST
  be modeled with direct script execution (ExecStartPre) or explicit DAG
  prerequisites, never with a make call.
- All dependency relationships MUST be expressed in the static Make graph.
- Control flow via recursive Make invocation is forbidden.
- Capability checks and preflight validation MUST be modeled as explicit
  dependencies or standalone verification targets, not invoked imperatively.

Rationale:

- Recursive Make bypasses dependency visibility.
- It breaks determinism and auditability.
- It introduces hidden execution order and side effects.
- It defeats Make’s core purpose as a declarative build graph.

Any Makefile that invokes $(MAKE) inside a recipe is invalid
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Makefile shell constructs

-------------------------------------------------------------------------------

Makefile recipes MUST NOT use shell here-documents (<<EOF or variants).

Rules:

- Here-documents are forbidden in all Makefile recipes
- Multi-line shell logic MUST be expressed using:
  - single-line commands
  - explicit shell scripts
  - or external script files
- Makefile recipes MUST remain line-oriented and tab-prefixed

Rationale:

- GNU Make does not parse here-documents reliably
- Here-documents introduce non-local syntax errors
- Failures manifest as misleading "missing separator" errors
- Debugging becomes non-deterministic and error-prone

Enforcement:

- Any Makefile containing a here-document is invalid
- Review MUST reject such changes
- Refactoring to external scripts is mandatory

This is a structural invariant, not a stylistic preference
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: File size & structural limits

-------------------------------------------------------------------------------

No Makefile may exceed 10000 characters.

Rationale:

- Files beyond this size become non-local to review
- Ownership boundaries blur
- Accidental coupling and overlap become likely

Enforcement:

- If a Makefile exceeds this limit, responsibilities MUST be split
  along existing ownership boundaries.
- Splitting MUST NOT introduce new behavior, targets, or semantics.
- The resulting files MUST preserve identical dependency graphs
  and execution behavior.

This is a structural invariant, not a stylistic guideline
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Stamp convergence state

-------------------------------------------------------------------------------

Every stamped target records convergence in a deterministic, sharded stamp.

Rules:

- Stamp paths MUST be derived from a SHA-256 of the logical stamp key as
    $(STAMP_DIR_ROOT)/<h[0:2]>/<h[2:5]>/<full-hash>.stamp
- Stamp files MUST use the unified six-field format:
    version=..., sha256=..., owner=..., group=..., perm=..., type=...
- Fast-path convergence checks MUST exit 0 only when all six fields match.
- Every stamp write MUST guarantee the sharded parent directory exists.
- Fast-path and write logic MUST reside in authoritative scripts
  (scripts/stamp-fastpath.sh, scripts/stamp-write.sh); Makefile macros
  MUST remain thin wrappers without inline stamp field logic.
- Legacy stamps MUST be migrated via stamps-migrate, not left to fail
  doctor validation.
- stamps-doctor MUST fail loudly on any malformed stamp file.
- Absolute fast-path behavior is subject to the Fast-Path Semantics
  Invariant of the Assistant Change-Safety Extensions contract.

Rationale:

- Prevents nondeterministic stamp placement and silent convergence misses.
- Preserves single producer authority for stamp state.
- Makes drift detection stable across reruns and parallel builds.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Documentation correctness

-------------------------------------------------------------------------------

All comments that describe structure, ordering, ownership, or intent
are normative and MUST be correct.

This applies to:

- File headers
- Section headers
- Module inclusion order descriptions
- Target ownership descriptions
- Any comment that explains "what this is" or "how this is wired"

In particular:

- Any comment describing inclusion order MUST exactly match the
  actual include order in the file.
- Any comment describing ownership or responsibility MUST match
  the actual owning target or module.
- Any comment describing behavior or semantics MUST reflect
  current reality, not historical intent.

Comments are documentation-as-law:

- A misleading comment is a contract violation.
- A stale comment is a bug.
- Updating code without updating its descriptive comments
  is forbidden.

If code and comments disagree, the system is considered invalid
until corrected.

Enforcement:

- Any change that alters structure, ordering, ownership, or behavior
  MUST update the corresponding descriptive comments in the same change.
- Review MUST reject changes where comments and code diverge,
  even if runtime behavior is otherwise correct.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Single Producer Authority

-------------------------------------------------------------------------------

Every mutable artifact, state transition, or lifecycle
must have exactly one authoritative producer.

- Multiple implementations of the same lifecycle are forbidden.

- Makefiles MUST NOT reimplement logic that already exists
  in an authoritative script.

- Scripts MUST NOT reimplement logic already owned by
  another authoritative script.

- Systemd units, Make targets, wrappers, orchestration layers,
  and deployment helpers MAY invoke a producer,
  but MUST NOT duplicate producer logic.

- Any state transition must have exactly one authoritative
  implementation.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Content addressing & hashing

-------------------------------------------------------------------------------

Deployment and drift detection rely on SHA-256 content hashing.

The router platform MUST provide SHA-256 hashing via one of:

- sha256sum
- busybox sha256sum

Implementations MUST accept either form.

Requiring a standalone sha256sum binary is forbidden.

Any deployment logic that rejects BusyBox sha256sum
is a contract violation
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Non-goals

-------------------------------------------------------------------------------

This document intentionally does NOT define:

- Performance targets
- Feature roadmaps
- User experience guarantees
- Operational SLAs
- Organizational policy

Rationale:

- Contracts define invariants, not aspirations
- Mixing goals with invariants weakens both
- Non-goals are explicit to prevent scope creep

Any attempt to encode goals, preferences, or aspirations
as contracts is a contract violation
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Execution root & working directory confinement

-------------------------------------------------------------------------------

All control-plane scripts MUST execute with a well-defined execution root.

Rules:

- Every script deployed to the router MUST explicitly set its working
  directory at startup.
- The working directory MUST be the directory containing the script itself.
- Relative paths MUST be resolved exclusively within this directory tree.
- Reliance on caller-provided working directories is forbidden.

Enforcement:

- Scripts MUST perform an explicit directory change at startup.
- Failure to establish the execution root MUST abort execution immediately.

Rationale:

- Prevents accidental writes to arbitrary filesystem locations
- Ensures deterministic artifact placement
- Eliminates execution-context ambiguity
- Makes side effects auditable and inspectable

Any script that emits files relative to an implicit or inherited working
directory is a contract violation
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Write confinement & side-effect boundaries

-------------------------------------------------------------------------------

Control-plane scripts MUST NOT write outside their declared ownership scope.

Rules:

- Each script MUST have a single, declared output directory.
- All file creation, modification, or deletion MUST occur within this scope.
- Writing to parent directories or unrelated paths is forbidden.
- Temporary files MUST be created within the same confined scope.

Confidentiality:

- Materialized intent, keys, or derived artifacts MUST NOT be written
  to shared, global, or user home directories.
- Leakage of control-plane artifacts outside the confined scope
  is a critical contract violation.

Enforcement:

- Scripts MUST fail if an output path resolves outside the allowed scope.
- Silent redirection or fallback paths are forbidden.

Rationale:

- Prevents accidental disclosure of sensitive material
- Enables reliable cleanup and disaster recovery
- Makes filesystem effects predictable and reviewable

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Dump locality & inspectability

-------------------------------------------------------------------------------

All compiled dumps MUST be emitted into a canonical, inspectable location.

Rules:

- plan.tsv, alloc.tsv, and keys.tsv MUST be written to the same directory
  as the compiler scripts.
- Dump locations MUST NOT depend on invocation context.
- Dump emission MUST be atomic and overwrite previous dumps.

Observability:

- Dump files MUST be discoverable without prior knowledge of execution context.
- Inspecting dumps MUST NOT require guessing or searching the filesystem.

Rationale:

- Dumps are authoritative database snapshots
- Their location is part of the contract
- Inspectability is a correctness requirement, not a convenience

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Connectivity preservation & management access

-------------------------------------------------------------------------------

Loss of LAN connectivity or management access is the highest-severity failure.

Rules:

- Firewall changes MUST preserve uninterrupted LAN connectivity at all times
- Router management access (SSH, HTTPS) MUST remain reachable from the LAN
- Intranet access for LAN users MUST NOT be disrupted by firewall changes
- Internet access for LAN users MUST NOT be interrupted by control-plane
  deployment or firewall mutation

Protected services (non-exhaustive):

- SSH access to the router (TCP/22 or configured alternative)
- HTTPS access to the router and NAS (TCP/443)
- Administrative access ports explicitly declared as critical (e.g. TCP/2222)

Failure semantics:

- Any change that risks loss of connectivity is forbidden
- Any firewall logic that could transiently drop management access
  is a contract violation
- Safety of existing connectivity takes precedence over architectural
  cleanliness, refactoring, or optimization

Enforcement:

- Firewall implementations MUST explicitly preserve critical allow rules
- Review MUST reject any change that removes or weakens connectivity guarantees
- Connectivity preservation MUST be validated before deployment

Rationale:

- The router is a family-critical infrastructure component
- Loss of connectivity has immediate real-world impact
- Recoverability is irrelevant if access is lost
- Safety dominates elegance

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Router mutation exclusivity

-------------------------------------------------------------------------------

All mutation of router runtime state (firewall, routing, interfaces, services)
MUST occur exclusively inside router-resident scripts deployed under
/jffs/scripts/.

Rules:

- Makefile recipes MUST NOT invoke iptables, ip6tables, nft, sysctl,
  or any other router-mutating command directly.
- Makefile recipes MUST NOT stream commands over SSH for execution.
- Router state MUST NOT be mutated via ad-hoc SSH command execution.
- All router mutations MUST be performed by a deployed script that:
  - resides under /jffs/scripts/
  - is owned by exactly one Make target
  - is deployed atomically
  - is executable independently of the control plane

Rationale:

- Prevents partial execution and mid-flight failure
- Preserves atomicity and rollback guarantees
- Enforces single-writer ownership
- Keeps control-plane logic off the router
- Makes runtime behavior auditable and reconstructible

Any Makefile that mutates router state without deploying and invoking
a router-resident script is invalid
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: License & reuse

-------------------------------------------------------------------------------

This contract text is licensed for use, reuse, and adaptation under the
following conditions:

- Attribution to the original author is required
- Modifications MUST be clearly documented
- Derived contracts MUST preserve or strengthen invariants
- Misrepresentation of modified contracts as original is forbidden

This license applies to the contract text itself,
independent of any code governed by it.

Use of this contract implies acceptance of its terms
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Interface lifecycle & revocation

-------------------------------------------------------------------------------

Each WireGuard interface has an explicit lifecycle state.

States:

- active     → fully supported and rendered
- deprecated → still rendered, scheduled for removal
- revoked    → MUST NOT be rendered or deployed

Rules:

- Every interface MUST declare exactly one lifecycle state
- Revoked interfaces MUST NOT appear in any compiled dump
- Deprecated interfaces MAY be rendered but MUST emit a warning
- Lifecycle transitions MUST be explicit and version-controlled

Grace periods:

- Deprecation MAY include a documented revocation date
- Enforcement of revocation dates MUST be deterministic

Rationale:

- Prevents silent zombie interfaces
- Enables controlled peer migration
- Makes interface retirement auditable and predictable

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Interface host binding

-------------------------------------------------------------------------------

WireGuard interfaces are host-bound and immutable.

Rules:

- Each interface is bound to exactly one host
- Host binding MUST NOT change over the lifetime of an interface
- Changing host requires interface replacement
- Interface replacement implies new server key material

Migration semantics:

- Live migration of an interface between hosts is forbidden
- Replacement MUST be explicit and disruptive by design

Rationale:

- Host identity defines trust, routing, and firewall authority
- Migration would introduce ambiguous state and hidden coupling
- Replacement preserves auditability and correctness

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: NAT66 capability constraints

-------------------------------------------------------------------------------

NAT66 is an explicit, opt-in capability.

Rules:

- NAT66 MUST NOT be enabled implicitly
- NAT66 MAY be enabled on any host only if explicitly requested
- NAT66 requests MUST fail if IPv6 egress is unavailable
- Renderers MUST NOT infer or synthesize NAT66 behavior

Host semantics:

- Router-hosted NAT66 is expected and supported
- NAS-hosted NAT66 is permitted but MUST be explicit

Rationale:

- Prevents accidental IPv6 policy changes
- Preserves safety while allowing controlled experimentation

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Routing authority

-------------------------------------------------------------------------------

Routing authority is centralized on the router.

Rules:

- Routing intent MAY originate from any host
- Only the router may install or modify routing state
- Router MAY refuse routing intent that violates firewall or
  connectivity preservation contracts

Rationale:

- Preserves a single source of routing truth
- Prevents split-brain routing behavior
- Aligns with Step 6 firewall invariants

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Host identity

-------------------------------------------------------------------------------

The WireGuard control plane recognizes exactly two hosts:

- router
- nas

Rules:

- All interfaces MUST be bound to one of these hosts
- Introducing additional hosts requires an explicit contract amendment
- Host identity is semantic, not address-based

Rationale:

- Prevents accidental expansion of the trust and routing domain
- Makes host authority explicit and reviewable

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Output icon semantics

-------------------------------------------------------------------------------

This contract defines the canonical icon set for all operator‑visible output produced by Makefiles, shell scripts, and deployment tooling. Icons are part of the system’s observable behavior and MUST remain stable, intentional, and semantically consistent.

Scope:

- Applies to all scripts under scripts/, all Makefile targets under mk/, all router-deployed scripts, and all operator-facing output (stdout and stderr).
- Does NOT apply to documentation, markdown files, or comments.

Invariants:

- The icon set is normative.
- Each icon has a single, unambiguous meaning.
- Icons MUST NOT be repurposed across semantic categories.
- Icons MUST NOT be replaced, substituted, or visually drifted without an explicit contract amendment.

Canonical icon set:

  Success: "✅"
  Failure: "❌"
  Warning: "⚠️"
  Information: "ℹ️"
  Unchanged: "◽"

Rules:

- Scripts MUST use only the icons defined in this contract.
- New icons MUST NOT be introduced without an explicit contract amendment.
- Icons MUST NOT be replaced with ASCII fallbacks except in environments that cannot render Unicode; such
  exceptions MUST be documented and justified.
- Icons MUST appear at the beginning of status lines unless a script’s formatting requires otherwise.
- Icons MUST NOT be used decoratively; every icon conveys semantic meaning.
- Output MUST remain stable across versions unless a contract amendment explicitly changes icon semantics.

Rationale:

- Ensures consistent operator ergonomics across all scripts.
- Prevents semantic drift and accidental redefinition of output meaning.
- Makes logs, CI output, and router‑side execution predictable and greppable.
- Aligns unchanged state with existing informational semantics.
- Establishes a stable visual grammar for all future tooling.

Enforcement status:
  enforceable but not yet enforced

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: Contract for the AGE key

-------------------------------------------------------------------------------

Authoritative truth:

Location: /etc/sops/keys/age.key

Owner: root:root, mode 600

Single instance: exactly one key, never regenerated in place

KeePass: Homelab/Infrastructure/AgeKey must match /etc/sops/keys/age.key

Operators: never generate their own keys under $HOME/.config/sops

Bootstrap: may create the key only if it does not exist; must never overwrite an existing key.

-------------------------------------------------------------------------------

-------------------------------------------------------------------------------

CONTRACT: NAS IPv6 forwarding and RA acceptance

-------------------------------------------------------------------------------

Setting net.ipv6.conf.all.forwarding = 1 is required for WireGuard and
Tailscale to route IPv4/IPv6 traffic.  However, the Linux kernel silently
forces accept_ra = 0 on all interfaces when any forwarding flag is active.
This removes the IPv6 default route the NAS receives via Router Advertisement
from the router.  The result is a silent IPv6 black hole for every wgN client
that tunnels IPv6 traffic through the NAS.

Invariants:

- net.ipv6.conf.eth0.accept_ra = 2 MUST be present in
  config/sysctl.d/99-homelab-forwarding.conf.
- It MUST appear AFTER the forwarding = 1 lines so intent is explicit.
- Value 1 is NOT sufficient (suppressed by forwarding=1).
- Value 2 = "accept RAs even when forwarding is active" (RFC 4861 §6.2.3).
- The make target ensure-accept-ra MUST pass after every sysctl install.
- The make target ensure-ipv6-default-route MUST be included in the
  converge sequence.

Rationale:

- Without this setting wg7 clients on a LAN PC experience an IPv6 black
  hole even though the WireGuard tunnel is established.
- The fix is a single sysctl line; not applying it is a latent defect in
  every NAS deployment.

Enforcement status:
  enforced (sysctl-preflight guard + ensure-accept-ra target)

-------------------------------------------------------------------------------

CONTRACT: WireGuard public endpoint

-------------------------------------------------------------------------------

All generated WireGuard client configurations MUST use the bare domain
bardi.ch as the [Peer] Endpoint, never a sub-domain.

Invariants:

- Endpoint = `bardi.ch:<port>`  MUST appear in every generated client config.
- Endpoint = `router.bardi.ch:<port>` is FORBIDDEN.
- Endpoint = `<any sub-domain>:<port>` is FORBIDDEN.
- No Unbound local-data record for bardi.ch (bare) MUST exist; it MUST
  resolve via public DNS to the WAN IP on all network segments.

Rationale:

- router.bardi.ch is resolved by Unbound split-horizon to 10.89.12.1
  (router LAN IP).  NAS-hosted WireGuard interfaces (wg1–wg15) listen on
  the NAS (10.89.12.4), not on the router.  A LAN client using
  `router.bardi.ch:<NAS port>` sends its handshake to the router, which has
  no listener on that port, producing a silent black hole.
- bardi.ch has no split-horizon override and always resolves to the WAN IP
  via public DNS, producing consistent behaviour from LAN (NAT hairpin) and
  WAN (direct forwarding).

Enforcement status:
  enforceable (wg-generate-configs.sh hardcodes DNS_TOPDOMAIN_NAME as endpoint)

-------------------------------------------------------------------------------

CONTRACT: Router Control‑Plane Contracts

-------------------------------------------------------------------------------

This document defines the **authoritative, non‑negotiable contracts** governing the router converge pipeline.
It is the single source of truth for:

- Convergence semantics
- Drift detection boundaries
- Exit‑code guarantees
- Lifecycle separation
- Privilege boundaries
- Atomicity rules

Any commit violating these contracts must be rejected.

Section 1: Control‑Plane DAG

                   ┌──────────────────────────────┐
                   │  secrets-ready               │
                   └──────────────┬───────────────┘
                          │
                          ▼
                   ┌──────────────────────────────┐
                   │ ensure-host-default-route    │
                   └──────────────┬───────────────┘
                          │
                          ▼
                   ┌──────────────────────────────┐
                   │ router-bootstrap-primitives  │
                   │  • run-as-root               │
                   │  • install-cert.sh           │
                   │  • reset-router.sh           │
                   └──────────────┬───────────────┘
                          │
                          ▼
                   ┌──────────────────────────────┐
                   │ ensure-router-ula            │
                   └──────────────┬───────────────┘
                          │
                          ▼
                   ┌──────────────────────────────┐
                   │ ensure-router-known-hosts    │
                   └──────────────┬───────────────┘
                          │
                          ▼
              ┌──────────────────────────────────────────────────────┐
              │ router-install-scripts                               │
              │  (vectorized IFC: global drift detection)            │
              └──────────────────────────────────────────────────────┘

Manual override path:
router-install-%  →  single-file IFC (local drift detection)

Section 2: Control‑Plane Contract Table

Node: secrets-ready

- Convergence Strategy: Precondition
- Drift Detection Scope: N/A
- Primary Contract Responsibility: Ensure SOPS + ephemeral decrypt pipeline is active
- Exit Code Semantics: 0 success, non‑zero failure

Node: ensure-host-default-route

- Convergence Strategy: Sequential
- Drift Detection Scope: Local
- Primary Contract Responsibility: Guarantee router reachability before SSH converge
- Exit Code Semantics: Always 0

Node: router-bootstrap-primitives

- Convergence Strategy: Sequential (3× single‑file IFC)
- Drift Detection Scope: Local
- Primary Contract Responsibility: Install/repair run-as-root, install-cert.sh, reset-router.sh
- Exit Code Semantics: 0 no change, 3 changed, non‑zero failure

Node: ensure-router-ula

- Convergence Strategy: Atomic (single‑file IFC)
- Drift Detection Scope: Local
- Primary Contract Responsibility: Maintain /etc/homelab/router-ula
- Exit Code Semantics: 0 no change, 3 changed, non‑zero failure

Node: ensure-router-known-hosts

- Convergence Strategy: Sequential
- Drift Detection Scope: Local
- Primary Contract Responsibility: Ensure NAS host key exists in /root/.ssh/known_hosts
- Exit Code Semantics: Always 0

Node: router-install-scripts

- Convergence Strategy: Atomic batch (vectorized IFC)
- Drift Detection Scope: Global
- Primary Contract Responsibility: Converge all router scripts via batched drift detection
- Exit Code Semantics: 0 no drift, 3 changed, non‑zero failure

Node: router-install-%

- Convergence Strategy: Atomic (single‑file IFC)
- Drift Detection Scope: Local
- Primary Contract Responsibility: Manual override: install exactly one script
- Exit Code Semantics: 0 no change, 3 changed, non‑zero failure

Section 3: Control‑Plane Invariants

INV‑01 — Atomicity Boundary

- Multi‑file operations must be batch‑atomic.
- Single‑file operations must be single‑file atomic.
- No converge step may leave a partial state.

INV‑02 — Drift Detection Scope

- Global drift detection is reserved exclusively for router-install-scripts.
- Single‑file converge must never influence global drift state.

INV‑03 — Exit‑Code Purity

- All IFC nodes must strictly adhere to:
- 0 = no change
- 3 = changed
- non‑zero = failure

INV‑04 — Bootstrap Priority

- Bootstrap primitives must execute before any operational converge.
- They are the root of the DAG.

INV‑05 — Lifecycle Separation

- Infrastructure lifecycle (bootstrap, ULA, known_hosts) must remain separate from operational lifecycle (script converge).

INV‑06 — Privilege Boundary Integrity

- No converge step may bypass run-as-root.
- No implicit privilege escalation is allowed.

INV‑07 — Deterministic Hash Inputs

- Drift detection must hash only file contents, never filenames or metadata.
- Hash order must be sorted before combining.

INV‑08 — No Hidden State

- All dependencies must be explicit in the DAG.
- No converge step may rely on implicit state.

INV‑09 — Idempotency Guarantee

- Every converge step must be idempotent.
- Running the same target twice must produce the same result.

INV‑10 — SSH Boundary Discipline

- Remote operations must use a single SSH boundary per converge step.
- Vectorized IFC must use exactly one SSH call for drift detection.

Section 4: Contract Stability

This document defines stable, versioned, enforceable contracts.
Any modification must:

- Strengthen invariants
- Preserve atomicity
- Preserve drift‑detection boundaries
- Preserve exit‑code semantics
- Preserve DAG structure

Breaking changes require explicit contract evolution.

===============================================================================

End of contracts.md

===============================================================================
