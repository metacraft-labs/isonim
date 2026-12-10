# Citing specifications from this public repository

IsoNim is public. The specifications, milestone plans, status files and issue
records it is built against live in repositories that are **not** public. The
Metacraft repository policy's public/private boundary rule says a public
repository must never name or link a private one: a reader cannot follow the
link (it 404s for them), and the name itself is private information.

This file has two parts:

1. **The citation form.** This is the one place that defines what a citation
   means and where it resolves.
2. **The open decision** about how this repository should cite its private
   specifications at all. It is **proposed, awaiting the owner's decision**.

## 1. The citation form

Cite a specification document as a handle:

```
spec:<store>/<path-inside-the-store>[ § <section>]
```

An issue record may also be cited in prose by its slug, with the store handle
in front: `spec:isonim issue <slug>` or `spec:isonim issues <slug> and <slug>`.
Most IsoNim test headers cite issues this way, often with the slug wrapped
across lines.

| `<store>`    | What it is                                                     |
| ------------ | -------------------------------------------------------------- |
| `isonim`     | IsoNim's own specifications, milestones and issues             |
| `reprobuild` | The Reprobuild build tool's specifications and milestones      |
| `codetracer` | CodeTracer's specifications, methodologies and architecture    |
| `metacraft`  | Cross-project engineering policies                             |
| `guidelines` | The Metacraft development guidelines (repository requirements) |

Rules:

- **Never** write the repository name, a relative path that leaves this repo
  (`../../<repo>/...`), a GitHub URL or a workspace path (`~/metacraft/<repo>`)
  for a private store. `tests/test_no_private_spec_store_names.py` (run by
  `just test-c`) refuses tracked files that name one.
- `<path>` is the document's path inside its store as far as it is known. The
  `reprobuild` store has been reorganised into `spec/`, `milestones/` and
  `issues/`, and its handles use that layout. The other stores' handles keep
  the paths they were cited with.
- Rationale belongs in the citing comment itself. A handle says where the
  canonical text lives; a reader without access to the store must still be
  able to understand the code from the comment alone.

**Where handles resolve.** For people with access, the mapping from `<store>`
to its repository is kept outside this repository, in the private workspace
documentation. It is deliberately not written here. That keeps repository
names out of the text, not out of reach: a store name plus a guess at the
suffix is often enough to find the repository, which is still private. For everyone else, a
handle does not resolve; see the decision below.

## 2. Open decision: how a public repository cites private specifications

**Status: proposed, awaiting the owner's decision.** Recorded 2026-12-10 while
working on the issue about public examples that cite a private specs repository
under a dead name. That issue also records the workspace-wide version of this
question, and says each repository should follow the workspace-wide decision
rather than make its own. The workspace-wide decision has not been recorded
yet. What follows is this repository's proposal for that decision, and a state
that is ready for whichever way it goes.

### The question

Before this change, the tree had 307 lines, across 123 files, that named
seven private specification repositories by name. 193 of those lines were
issue citations ("<repo> issue <slug>") naming IsoNim's own current store. They appeared in doc comments,
test headers, CI comments, migrations, contributor docs and agent prompts, and
included two relative Markdown links that pointed outside the repository. One
of those repositories had also been renamed and reorganised, so its citations
did not resolve even for people with access. How should a public repository
point at private design documents?

### Options

**A. Publish the cited documents.** Move or mirror the cited specifications
into a public home, such as this repository's `docs/` or a public specs
repository, and cite them by public URL.

- Serves the public reader. It is the only option where citations actually
  resolve for everyone.
- Needs a per-document review of what may be published. Milestone plans,
  status files and issue records are internal planning artifacts and should
  stay private under every option, so this option covers only the design
  specifications.
- Cost: an editorial pass, plus ongoing work to keep the public copy current.
  It cannot be done from this repository alone.

**B. Strip the citations.** Remove every pointer from the public tree, and
record the pointers in the private workspace sidecar for this repository.

- Complies with the boundary rule most strictly.
- Drops the "why" trail that maintainers use: a comment such as "see § 3.1 of
  the patch-loading lifecycle spec" becomes nothing.
- Does not scale. Most citations are inline rationale, not standalone pointers
  a sidecar can hold, and the larger public repositories have hundreds of
  them.

**C. Opaque handles (recommended).** Replace repository names with a stable,
repository-free handle (`spec:<store>/<path>`), define the handle in one public
file (this one), and keep the store-to-repository mapping private.

- No private repository name, link or URL remains in the public tree. A gate
  keeps it that way, and the gate stores the forbidden names as digests so it
  does not publish them either.
- Maintainers keep a precise, greppable pointer. The handle survives the next
  rename or reorganisation because only the private mapping changes.
- The public reader still cannot open the document. The handle tells them a
  spec exists and what it is called, nothing more, so comments must carry the
  rationale themselves (rule 3 above).
- A strict reading of the boundary rule ("never reference or cite") could
  count document *titles* as citations. If the owner reads it that way, C
  becomes a step towards B, not an end state.

### Prior art

This draws on general knowledge of these projects; nothing was fetched for this
record.

- **Google's open-sourced code** (TensorFlow, Abseil and others) routinely
  carries `b/<number>` bug references and `go/<name>` short links. These are
  opaque handles that resolve only inside the company: option C.
- **Bazel** publishes its design documents in a public proposals repository,
  and **Kubernetes** (KEPs) and **Nix** (RFCs) do the same. Public code cites a
  public design record: option A. The underlying design discussion still
  happens elsewhere, but what the code cites is public.
- **Spack** and **BuildXL** keep their design rationale in public docs or in
  the code itself. No cited private store exists: option A, or inlining.

Every project that cites design records from public code ends up at A or C.
None of them strip the citations (B).

### Recommendation and evidence

Adopt **C now**, and treat **A as the destination for design specifications**
(not milestones, statuses or issues) whenever the owner decides they can be
published. C is the precondition for A: once every citation is a
`spec:<store>/` handle, publishing a store only means stating its public base
URL in the table in part 1, and no file that cites it changes.

### What changes under each decision

- **C accepted:** nothing more. The private sidecar should list the store
  mapping.
- **A chosen:** add a "public base" column to the table in part 1 for each
  published store, and publish the documents. Handles stay as they are. Any
  milestone, status or issue handle (`*.milestones.org`, `*.status.org`,
  `issues/...`) stays opaque, or moves to B if the owner wants none in public.
- **B chosen:** delete the handles. Every one of them matches `spec:[a-z]+`,
  so the sweep is mechanical to find, but each comment needs a human edit to
  keep its rationale readable. The gate stays as it is.

### Out of scope for this record

The tree also depends on, and therefore names, private *code* repositories:
the web consumer that the browser tests build against, and the manifests
repository that CI checks out. These are build dependencies, not citations.
Whether a public repository may name a private build dependency is the same
boundary question in another shape, and is left to the workspace-wide
decision.
