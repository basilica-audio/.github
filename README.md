# basilica-audio/.github

Organisation-level assets shared by every repository in the [Basilica Audio](https://github.com/basilica-audio)
plugin suite.

| Path | What it is |
| --- | --- |
| [`profile/README.md`](profile/README.md) | The organisation profile page shown at github.com/basilica-audio |
| [`release-notes/`](release-notes/) | Composite action that publishes a release body from a repository's own `CHANGELOG.md` plus the suite-wide download, signing and install footer |
| [`checksum-and-upload/`](checksum-and-upload/) | Composite action that uploads each release archive together with its `.sha256` |
| [`validate-macos/`](validate-macos/) | pluginval (strictness 10) and auval on both slices of a Universal Binary |
| [`test-macos-x86_64/`](test-macos-x86_64/) | Runs the x86_64 slice of the test executable under Rosetta |
| [`test-macos-sanitized/`](test-macos-sanitized/) | Debug test build with AddressSanitizer and UndefinedBehaviorSanitizer |
| [`docs/adr/`](docs/adr/) | Architecture decision records that bind the whole suite, rather than one plugin |

## Referencing the actions

Pin by full commit SHA with the release tag as a comment, as for any third-party action:

```yaml
- uses: basilica-audio/.github/validate-macos@<commit-sha> # v1
```

Dependabot's `github-actions` ecosystem then proposes updates. `release-notes@main` and
`checksum-and-upload@main`, which the release workflows use today, keep working; changes to either
stay backward compatible.

## macOS CI actions

In the macOS leg of `ci.yml`, after build and ctest:

```yaml
- uses: basilica-audio/.github/test-macos-x86_64@<commit-sha> # v1

- uses: basilica-audio/.github/validate-macos@<commit-sha> # v1
  timeout-minutes: 20
  with:
    vst3-path: ${{ steps.artefacts.outputs.vst3_path }}
    component-path: ${{ steps.artefacts.outputs.component_path }}
    au-subtype: Lnct # the plug-in's PLUGIN_CODE
```

As a separate job after checkout:

```yaml
- uses: basilica-audio/.github/test-macos-sanitized@<commit-sha> # v1
```

`validate-macos` retries an AU pass (native arm64 or translated x86_64) once if, and only if, the runner's virtual GPU
driver aborts it (`AppleParavirtCommandBuffer.mm`). Nothing else is retried.

## `release-notes` — the shared release body

Each plugin's `release.yml` calls this action twice for a tag:

```yaml
- uses: basilica-audio/.github/release-notes@main
  with:
    tag: ${{ github.ref_name }}
    token: ${{ github.token }}
    include-assets: 'false'   # release-creating job: nothing is uploaded yet
```

```yaml
- uses: basilica-audio/.github/release-notes@main
  with:
    tag: ${{ github.ref_name }}
    token: ${{ github.token }}
    include-assets: 'true'    # after the platform jobs: renders the real asset list
```

The first call creates the release with the changelog section and the footer, so a failed platform
build still leaves a readable release page. The second rewrites the body once the archives are
attached, adding a Downloads table built from the assets that actually exist.

**A tag with no matching `## [x.y.z]` section in `CHANGELOG.md` fails the job.** That is deliberate:
publishing a release page that says nothing is the problem this action exists to solve. Set
`allow-missing-changelog-section: 'true'` if a particular tag genuinely has no entry.

See [`release-notes/action.yml`](release-notes/action.yml) for the full input list.
