#!/usr/bin/env bash

# Structural regression test for release-critical GitHub Actions gates.
#
# The test parses the workflow as YAML rather than relying only on text search,
# then mutates a temporary copy to prove that stale Xcode and raw SwiftLint
# strict invocations are rejected by the contract.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORKFLOW_PATH="${1:-$REPO_ROOT/.github/workflows/ci.yml}"

fail() {
    printf 'ci-workflow-contract: FAIL: %s\n' "$1" >&2
    exit 1
}

check_workflow() {
    local workflow_path="$1"
    ruby -ryaml -e '
      workflow_path = ARGV.fetch(0)
      workflow = YAML.safe_load(File.read(workflow_path), aliases: false)
      job = workflow.fetch("jobs").fetch("app")

      # A documentation change skips the app job, so three things have to
      # hold: only a clear "true" skips it, the skip is decided from the paths
      # by the tested script, and `build-test`, the check a pull request shows,
      # always runs, checks the documentation itself and accepts nothing but a
      # successful app job or a rightful skip.
      sq = 39.chr
      changes = workflow.fetch("jobs").fetch("changes")
      changes_run = changes.fetch("steps").map { |step| step["run"] }.compact.join("\n")
      abort("changes must publish docs_only from its paths step") unless changes.fetch("outputs") == { "docs_only" => "${{ steps.paths.outputs.docs_only }}" }
      ["bash scripts/ci-docs-only.sh --self-test",
       "pull_request) docs_only=\"$(bash scripts/ci-docs-only.sh \"$PR_BASE\" \"$PR_HEAD\")\" ;;",
       "*) docs_only=false ;;"].each do |needle|
        abort("changes lacks #{needle.inspect}") unless changes_run.include?(needle)
      end
      abort("app must need changes and nothing else") unless job["needs"] == "changes"
      abort("app may only be skipped for documentation, found #{job["if"].inspect}") unless job["if"] == "needs.changes.outputs.docs_only != #{sq}true#{sq}"
      verdict = workflow.fetch("jobs").fetch("build-test")
      abort("build-test must wait for changes and app") unless verdict["needs"] == ["changes", "app"]
      abort("build-test must always run, a skipped check counts as passed") unless verdict["if"] == "always()"
      abort("build-test must not depend on a step that may fail quietly") if verdict.fetch("steps").any? { |step| step.key?("continue-on-error") }
      verdict_lines = verdict.fetch("steps").reject { |step| step.key?("if") }.map { |step| step["run"] }.compact.join("\n").lines.map(&:strip)
      ["python3 scripts/check-docs.py --self-test", "python3 scripts/check-docs.py", "bash scripts/scan-tracked-secrets.sh"].each do |command|
        abort("build-test must run #{command.inspect} on every change") unless verdict_lines.count(command) == 1
      end
      verdict_step = verdict.fetch("steps").last
      abort("the last step of build-test must be the verdict") unless verdict_step["name"] == "Verdict" && verdict_step["if"] == "always()"
      abort("the verdict must read both jobs") unless verdict_step["env"] == {
        "CHANGES" => "${{ needs.changes.result }}", "DOCS_ONLY" => "${{ needs.changes.outputs.docs_only }}", "APP" => "${{ needs.app.result }}"
      }
      accepted = verdict_step.fetch("run").lines.map(&:strip).map { |line| line[/\A([^\s"]+)\) /, 1] }.compact
      abort("the verdict accepts #{accepted.inspect}") unless accepted == ["success/false/success", "success/true/skipped", "*"]
      abort("the verdict must fail on everything else") unless verdict_step.fetch("run").match?(/^\s*\*\) .*exit 1 ;;$/)

      # 1.5 CI-FORK — two runner paths. Fork pull requests and every run of
      # the public mirror run on GitHub-hosted xcode-27 (a public repo never
      # gets an own runner), everything else on the Mac mini; one condition
      # decides both runs-on and HEALTHLOG_RUNNER, so the hosted-only steps
      # cannot drift from the runner choice.
      fork_condition = "github.event_name == '"'"'pull_request'"'"' && github.event.pull_request.head.repo.full_name != github.repository"
      hosted_condition = "!github.event.repository.private || (#{fork_condition})"
      runs_on = job.fetch("runs-on").to_s
      expected_runs_on = "${{ (#{hosted_condition}) && '"'"'xcode-27'"'"' || fromJSON('"'"'[\"self-hosted\", \"macOS\", \"healthlog-mini\"]'"'"') }}"
      abort("runs-on must pick xcode-27 for the public repo and forks and the Mac mini otherwise, found #{runs_on.inspect}") unless runs_on == expected_runs_on
      expected_runner_env = "${{ (#{hosted_condition}) && '"'"'hosted'"'"' || '"'"'mini'"'"' }}"
      runner_env = job.fetch("env", {}).fetch("HEALTHLOG_RUNNER", nil).to_s
      abort("HEALTHLOG_RUNNER must use the runs-on condition, found #{runner_env.inspect}") unless runner_env == expected_runner_env

      hosted_if = "env.HEALTHLOG_RUNNER == '"'"'hosted'"'"'"
      {
        "Install Xcode (hosted runner)" => [
          '"'"'version="27.2"'"'"',
          '"'"'app="/Applications/Xcode_${version}.app"'"'"',
          "pkgutil --check-signature",
          '"'"'sudo xcode-select -s "$app/Contents/Developer"'"'"',
          "exit 1"
        ],
        "Restore pinned Xcode archive (hosted runner)" => [],
        "Install pinned tooling (hosted runner)" => [
          "XcodeGen/releases/download/2.49.1/xcodegen.zip 85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b",
          "SwiftFormat/releases/download/0.63.0/swiftformat.zip 28c7802e11fa5ae113d903066439c6bb1be20a8ac1ad9709c42616a7e273fb0f",
          "SwiftLint/releases/download/0.65.1/portable_swiftlint.zip c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0",
          "shasum -a 256 -c -"
        ],
        "Provide Metal toolchain (hosted runner)" => ["xcodebuild -downloadComponent MetalToolchain"]
      }.each do |name, needles|
        found = job.fetch("steps").select { |step| step["name"] == name }
        abort("expected exactly one #{name} step") unless found.length == 1
        abort("#{name} must run only on the hosted runner") unless found.first["if"] == hosted_if
        needles.each { |needle| abort("#{name} lacks #{needle.inspect}") unless found.first.fetch("run").include?(needle) }
      end
      # #168: the hosted run takes the archive from the cache only; the
      # job that fills it runs by hand, hosted, without the repository code.
      restore = job.fetch("steps").find { |step| step["name"] == "Restore pinned Xcode archive (hosted runner)" }
      abort("the hosted Xcode archive must come from actions/cache/restore") unless restore["uses"].to_s.start_with?("actions/cache/restore@")
      cache_job = workflow.fetch("jobs").fetch("xcode-cache", nil)
      abort("the xcode-cache job is missing") if cache_job.nil?
      abort("xcode-cache must run only on workflow_dispatch") unless cache_job["if"] == "github.event_name == '"'"'workflow_dispatch'"'"'"
      abort("xcode-cache must run on a hosted runner") unless cache_job["runs-on"] == "macos-26"
      abort("xcode-cache must not check out the repository") if cache_job.fetch("steps").any? { |step| step["uses"].to_s.start_with?("actions/checkout") }
      # The verify steps check both runners; they must stay unconditional.
      ["Verify Xcode", "Verify Tooling"].each do |name|
        step = job.fetch("steps").find { |s| s["name"] == name }
        abort("#{name} must run on every runner") if step.nil? || step.key?("if")
      end

      steps = job.fetch("steps")

      # 2026-09-08 — CI runs on the self-hosted Mac mini; the Xcode pin is a
      # verification step against the selected Xcode of the machine, not a
      # setup-xcode download. The pinned literal must read 27.2.
      xcode_steps = steps.select { |step| step["name"] == "Verify Xcode" }
      abort("expected exactly one Verify Xcode step") unless xcode_steps.length == 1
      xcode_version = xcode_steps.first.fetch("run")[/expected="Xcode ([0-9.]+)"/, 1].to_s
      abort("expected Xcode 27.2, found #{xcode_version.inspect}") unless xcode_version == "27.2"

      lint_step = steps.find { |step| step["name"] == "Lint" }
      abort("Lint step is missing") unless lint_step
      lint_lines = lint_step.fetch("run").lines.map(&:strip).reject do |line|
        line.empty? || line.start_with?("#")
      end

      required_commands = [
        "swiftformat --lint .",
        "bash scripts/lint-strict-baseline.sh --self-test",
        "bash scripts/lint-strict-baseline.sh",
        "python3 scripts/i18n-guard.py --self-test",
        "python3 scripts/i18n-guard.py HealthLog",
        "scripts/check-strings.sh",
        "python3 scripts/check-visible-punctuation.py --self-test",
        "python3 scripts/check-visible-punctuation.py",
        "python3 scripts/check-plain-words.py --self-test",
        "python3 scripts/check-plain-words.py",
        "bash scripts/test-xcstrings-add.sh",
        "python3 scripts/l10n/merge-xcstrings.py --self-test",
        "python3 scripts/l10n/check-catalog-format.py --self-test",
        "python3 scripts/l10n/fill-placeholders.py --self-test",
        "python3 scripts/l10n/signoff-medical.py --self-test",
        "python3 scripts/l10n/check-catalog-format.py",
        "scripts/check-missing-strings.sh --self-test",
        "scripts/check-missing-strings.sh",
        "bash scripts/verify-function-body-baseline.sh --self-test",
        "bash scripts/verify-function-body-baseline.sh",
        "bash scripts/test-design-ratchets.sh",
        "bash scripts/design-ratchet.sh --check ${HL_RATCHET_BASE:+--base \"$HL_RATCHET_BASE\"}",
        "HL_RATCHET_BASE=\"$(git merge-base HEAD FETCH_HEAD 2>/dev/null || true)\"",
        "bash scripts/check-sheet-scaffold.sh --strict",
        "bash scripts/check-delete-ladder.sh --strict"
      ]
      required_commands.each do |command|
        count = lint_lines.count(command)
        abort("expected exactly one #{command.inspect}, found #{count}") unless count == 1
      end

      punct_self_test_index = lint_lines.index("python3 scripts/check-visible-punctuation.py --self-test")
      punct_gate_index = lint_lines.index("python3 scripts/check-visible-punctuation.py")
      abort("punctuation self-test must run before the live punctuation gate") unless punct_self_test_index < punct_gate_index

      # 1.5 Z1 — every catalog-workbench self-test runs before the live
      # catalog format gate.
      catalog_gate_index = lint_lines.index("python3 scripts/l10n/check-catalog-format.py")
      [
        "bash scripts/test-xcstrings-add.sh",
        "python3 scripts/l10n/merge-xcstrings.py --self-test",
        "python3 scripts/l10n/check-catalog-format.py --self-test",
        "python3 scripts/l10n/fill-placeholders.py --self-test",
        "python3 scripts/l10n/signoff-medical.py --self-test"
      ].each do |command|
        abort("#{command} must run before the live catalog format gate") unless lint_lines.index(command) < catalog_gate_index
      end

      i18n_self_test_index = lint_lines.index("python3 scripts/i18n-guard.py --self-test")
      abort("i18n-guard self-test must run before the live i18n gate") unless i18n_self_test_index < lint_lines.index("python3 scripts/i18n-guard.py HealthLog")

      # The release producer refuses on these two; CI runs them so that a
      # branch learns of a miss before a release does. Self-test first.
      [
        ["scripts/check-missing-strings.sh --self-test", "scripts/check-missing-strings.sh"],
        ["bash scripts/verify-function-body-baseline.sh --self-test", "bash scripts/verify-function-body-baseline.sh"]
      ].each do |self_test, gate|
        abort("#{self_test} must run before #{gate}") unless lint_lines.index(self_test) < lint_lines.index(gate)
      end

      # The design ratchet self-test runs before the three live checks, and the
      # ratchet in CI only compares: a run that rewrote it would pass on a
      # stale file.
      ratchet_self_test_index = lint_lines.index("bash scripts/test-design-ratchets.sh")
      [
        "bash scripts/design-ratchet.sh --check ${HL_RATCHET_BASE:+--base \"$HL_RATCHET_BASE\"}",
        "bash scripts/check-sheet-scaffold.sh --strict",
        "bash scripts/check-delete-ladder.sh --strict"
      ].each do |gate|
        abort("the design ratchet self-test must run before #{gate}") unless ratchet_self_test_index < lint_lines.index(gate)
      end
      if lint_lines.any? { |line| line.match?(%r{\Abash scripts/design-ratchet\.sh(\s|\z)}) && !line.include?("--check") }
        abort("CI must run the design ratchet with --check only")
      end
      base_index = lint_lines.index("HL_RATCHET_BASE=\"$(git merge-base HEAD FETCH_HEAD 2>/dev/null || true)\"")
      abort("the ratchet base must be set before the ratchet runs") unless base_index < lint_lines.index("bash scripts/design-ratchet.sh --check ${HL_RATCHET_BASE:+--base \"$HL_RATCHET_BASE\"}")

      self_test_index = lint_lines.index("bash scripts/lint-strict-baseline.sh --self-test")
      live_gate_index = lint_lines.index("bash scripts/lint-strict-baseline.sh")
      abort("baseline self-test must run before the live baseline gate") unless self_test_index < live_gate_index

      run_source = steps.map { |step| step["run"] }.compact.join("\n")
      contract_invocations = run_source.lines.map(&:strip).count("scripts/test-ci-workflow-contract.sh")
      abort("expected exactly one CI contract self-check, found #{contract_invocations}") unless contract_invocations == 1
      if run_source.match?(/^\s*swiftlint\s+lint\b[^\n]*--strict\b/)
        abort("raw swiftlint lint --strict bypasses the audited warning baseline")
      end

      # 09-15 — the SPM step is the module-purity gate. Invoked raw it was red
      # from a617af3f onwards with nothing noticing, and the manifest error
      # aborted before a file was compiled, so the claim it exists to enforce
      # had never been checked. A raw `swift build` here is a bypass in exactly
      # the same sense as a raw `swiftlint lint --strict` above: it reads only
      # an exit code, and it cannot see an `Invalid Source` warning or a build
      # that compiled nothing.
      run_lines = run_source.lines.map(&:strip).reject do |line|
        line.empty? || line.start_with?("#")
      end
      spm_self_test = run_lines.count("bash scripts/verify-spm-core-build.sh --self-test")
      spm_gate = run_lines.count("bash scripts/verify-spm-core-build.sh")
      abort("expected exactly one SPM core-build self-test, found #{spm_self_test}") unless spm_self_test == 1
      abort("expected exactly one SPM core-build gate, found #{spm_gate}") unless spm_gate == 1
      spm_self_test_index = run_lines.index("bash scripts/verify-spm-core-build.sh --self-test")
      spm_gate_index = run_lines.index("bash scripts/verify-spm-core-build.sh")
      abort("SPM self-test must run before the live SPM gate") unless spm_self_test_index < spm_gate_index
      raw_spm = run_lines.count { |line| line.match?(/\Aswift\s+build\b/) }
      abort("raw swift build bypasses the SPM core-build gate") unless raw_spm.zero?

      # 1.5 MATRIX — the iOS-18 launch guard (public #2). The symbol check runs
      # on the Release binary, which this step builds through the serialized
      # gate first; self-test before the live check; never runner-conditional.
      symbol_name = "Release links (no strong iOS 26 symbols)"
      symbol_steps = steps.select { |step| step["name"] == symbol_name }
      abort("expected exactly one #{symbol_name} step") unless symbol_steps.length == 1
      symbol_step = symbol_steps.first
      abort("#{symbol_name} must run on every runner") if symbol_step.key?("if")
      symbol_lines = symbol_step.fetch("run").lines.map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
      symbol_self_test = "bash scripts/verify-no-strong-ios26-symbols.sh --self-test"
      # The hosted runner gets two build jobs at a time, the Mac mini all.
      build_jobs = "${{ env.HEALTHLOG_RUNNER == #{sq}hosted#{sq} && #{sq}-jobs 2#{sq} || #{sq}#{sq} }}"
      release_build = "scripts/run-serialized-xcode-gate.sh \"ci-${{ github.run_id }}\" -- build -configuration Release -skipMacroValidation CODE_SIGN_IDENTITY=- #{build_jobs}"
      symbol_gate = "bash scripts/verify-no-strong-ios26-symbols.sh \"/tmp/dd-hl-ci-${{ github.run_id }}/Build/Products/Release-iphonesimulator/HealthLog.app/HealthLog\""
      [symbol_self_test, release_build, symbol_gate].each do |command|
        count = run_lines.count(command)
        abort("expected exactly one #{command.inspect}, found #{count}") unless count == 1
        abort("#{command.inspect} must sit in the #{symbol_name} step") unless symbol_lines.include?(command)
      end
      abort("symbol self-test must run before the Release build") unless symbol_lines.index(symbol_self_test) < symbol_lines.index(release_build)
      abort("the symbol check must read the Release build it follows") unless symbol_lines.index(release_build) < symbol_lines.index(symbol_gate)
      free_index = steps.index { |step| step["name"] == "Free the gate caches" }
      abort("the symbol check must run before the gate caches are freed") unless free_index.nil? || steps.index(symbol_step) < free_index

      # One Debug compile per run, like the release producer: build once for
      # testing, then both test gates run from those products. A `test` or a
      # second Debug `build` through the gate is the rebuild this removed.
      gate = "scripts/run-serialized-xcode-gate.sh \"ci-${{ github.run_id }}\""
      debug = "-configuration Debug -skipMacroValidation CODE_SIGN_IDENTITY=-"
      locale = "-testLanguage de -testRegion DE"
      q = 39.chr
      build_for_testing = "#{gate} -- build-for-testing #{debug} -enableCodeCoverage ${{ env.HEALTHLOG_RUNNER == #{q}hosted#{q} && #{q}NO#{q} || #{q}YES#{q} }} #{build_jobs}"
      unit_gate = "#{gate} --result-label unit -- test-without-building #{debug} #{locale} -enableCodeCoverage YES -only-testing:HealthLogTests"
      ui_classes = ["AuthJourneyUITest", "LoginBounceUITests", "WebLoginJourneyUITest", "DemoModeReviewerPathUITest"].map { |name| "-only-testing:HealthLogUITests/#{name}" }.join(" ")
      ui_gate = "#{gate} --result-label ui -- test-without-building #{debug} #{locale} -retry-tests-on-failure -test-iterations 2 #{ui_classes}"
      [build_for_testing, unit_gate, ui_gate].each do |command|
        count = run_lines.count(command)
        abort("expected exactly one #{command.inspect}, found #{count}") unless count == 1
      end
      abort("the Debug build must come before the unit gate") unless run_lines.index(build_for_testing) < run_lines.index(unit_gate)
      abort("the unit gate must come before the UI gate") unless run_lines.index(unit_gate) < run_lines.index(ui_gate)

      # 1.7.2 (public PR #55) — the hosted runner lost the job twice in the
      # single unit run. On the hosted runner the unit target runs in two
      # parts without coverage: each runs the whole target and skips the suites
      # of the other part; no part names a suite to run (the census refused
      # one whose tests had passed, run 50493655500). The Mac mini keeps the single
      # gate; neither path may run on the other runner, and no part may drop.
      mini_if = "env.HEALTHLOG_RUNNER != #{q}hosted#{q}"
      unit_step = steps.find { |step| step["run"].to_s.lines.map(&:strip).include?(unit_gate) }
      abort("the single unit gate must run on the Mac mini only, found #{unit_step && unit_step["if"].inspect}") unless unit_step && unit_step["if"] == mini_if
      split_name = "Split the unit suite (hosted runner)"
      part_names = ["Test — unit, part 1 of 2 (hosted runner)", "Test — unit, part 2 of 2 (hosted runner)"]
      part_gates = [
        "#{gate} --result-label unit-1 -- test-without-building #{debug} #{locale} -enableCodeCoverage NO -only-testing:HealthLogTests $(cat \"$RUNNER_TEMP/unit-part1-skips\")",
        "#{gate} --result-label unit-2 -- test-without-building #{debug} #{locale} -enableCodeCoverage NO -only-testing:HealthLogTests $(cat \"$RUNNER_TEMP/unit-part2-skips\")"
      ]
      split_steps = steps.select { |step| step["name"] == split_name }
      abort("expected exactly one #{split_name} step") unless split_steps.length == 1
      split_step = split_steps.first
      abort("#{split_name} must run only on the hosted runner") unless split_step["if"] == hosted_if
      ["unit-part1-skips", "unit-part2-skips", "-skip-testing:HealthLogTests/"].each do |needle|
        abort("#{split_name} lacks #{needle.inspect}") unless split_step.fetch("run").include?(needle)
      end
      part_steps = part_names.map do |name|
        found = steps.select { |step| step["name"] == name }
        abort("expected exactly one #{name} step") unless found.length == 1
        abort("#{name} must run only on the hosted runner") unless found.first["if"] == hosted_if
        found.first
      end
      part_steps.zip(part_gates, part_names).each do |step, command, name|
        count = run_lines.count(command)
        abort("expected exactly one #{command.inspect}, found #{count}") unless count == 1
        abort("#{command.inspect} must sit in the #{name} step") unless step.fetch("run").lines.map(&:strip).include?(command)
      end
      abort("#{split_name} must not name a suite to run") if split_step.fetch("run").include?("-only-testing:HealthLogTests/")
      build_index = steps.index { |step| step["run"].to_s.include?(" -- build-for-testing ") }
      order = [build_index, steps.index(split_step), steps.index(part_steps[0]), steps.index(part_steps[1])]
      abort("the hosted unit parts must follow the build and the split, in order") unless order == order.sort && order.uniq.length == 4
      abort("the second hosted unit part must check both parts together") unless part_steps[1].fetch("run").include?("for part in unit-1 unit-2; do")

      gate_actions = run_lines.select { |line| line.start_with?("scripts/run-serialized-xcode-gate.sh ") }.map { |line| line[/ -- (\S+)/, 1] }
      expected_actions = ["build-for-testing", "test-without-building", "test-without-building", "test-without-building", "test-without-building", "build"]
      abort("the gate must be entered for #{expected_actions.inspect}, found #{gate_actions.inspect}") unless gate_actions == expected_actions
      unless free_index.nil?
        test_steps = steps.each_index.select { |index| steps[index]["run"].to_s.include?(" -- test-without-building ") }
        abort("the test gates must run before the gate caches are freed") unless test_steps.all? { |index| index < free_index }
      end

      # The third static gate of the producer is not in the public mirror, so
      # it sits in a step of its own that runs where the script exists.
      quote = 39.chr
      wiring = steps.select { |step| step["name"] == "Verify citation wiring" }
      abort("expected exactly one Verify citation wiring step") unless wiring.length == 1
      abort("the citation wiring step must run the gate") unless wiring.first["run"].to_s.strip == "bash scripts/verify-sources-wired.sh"
      wiring_if = "hashFiles(#{quote}scripts/verify-sources-wired.sh#{quote}) != #{quote}#{quote}"
      abort("the citation wiring step may only depend on the script being there, found #{wiring.first["if"].inspect}") unless wiring.first["if"] == wiring_if

      tooling = steps.select { |step| step["name"] == "Release tooling self-tests" }
      abort("expected exactly one Release tooling self-tests step") unless tooling.length == 1
      tooling_lines = tooling.first.fetch("run").lines.map(&:strip)
      [
        "bash scripts/test-run-serialized-xcode-gate.sh",
        "bash scripts/test-gate-watchos.sh",
        "bash scripts/refresh-baselines.sh --self-test",
        "bash scripts/test-release.sh",
        "bash scripts/test-resolve-gate-destination.sh",
        "bash scripts/validate-phase07-handoff.sh --self-test",
        "bash scripts/test-allocate-build-number.sh",
        "bash scripts/test-asc-build-inventory.sh",
        "bash scripts/test-export-asc-contact.sh",
        "bash scripts/test-assert-release-behavioral-red.sh",
        "bash scripts/test-release-selectors.sh",
        "python3 scripts/verify-release-selectors.py",
        "bash scripts/test-candidate-manifest.sh",
        "bash scripts/test-upload-existing-testflight.sh"
      ].each do |command|
        abort("Release tooling self-tests lacks #{command.inspect}") unless tooling_lines.count(command) == 1
      end
      abort("the selector self-test must run before the live selector check") unless tooling_lines.index("bash scripts/test-release-selectors.sh") < tooling_lines.index("python3 scripts/verify-release-selectors.py")

      # Gates that ran nowhere in CI until 1.7 (WO17 gates). Each sits in a
      # step that depends only on its inputs being there, self-tests first.
      {
        "Scan tracked secrets" => ["hashFiles(#{quote}scripts/scan-tracked-secrets.sh#{quote}) != #{quote}#{quote}",
          ["bash scripts/scan-tracked-secrets.sh"]],
        "Frozen phase 06 inventories" => ["hashFiles(#{quote}.planning/phases/06-account-and-privacy-boundaries/06-AUTHENTICATED-EFFECT-INVENTORY.md#{quote}) != #{quote}#{quote}",
          ["bash scripts/test-validate-phase06-effect-inventory.sh",
           "bash scripts/test-validate-phase06-presentation-inventory.sh",
           "scripts/validate-phase06-effect-inventory.sh --verify-frozen .planning/phases/06-account-and-privacy-boundaries/06-AUTHENTICATED-EFFECT-INVENTORY.md",
           "scripts/validate-phase06-presentation-inventory.sh --verify-frozen .planning/phases/06-account-and-privacy-boundaries/06-PHI-PRESENTATION-INVENTORY.md"]],
        "Release manifests and pins" => ["hashFiles(#{quote}scripts/release-ui-tests.json#{quote}) != #{quote}#{quote}",
          ["python3 scripts/pin-relay-keys.py --check",
           "python3 scripts/refresh-ui-standard-baseline.py --check",
           "python3 scripts/l10n/sync-questionnaire-wording.py --self-test",
           "bash scripts/test-release-ui-manifest.sh",
           "python3 scripts/verify-release-ui-manifest.py"]]
      }.each do |name, (condition, commands)|
        found = steps.select { |step| step["name"] == name }
        abort("expected exactly one #{name} step") unless found.length == 1
        abort("#{name} may only depend on its inputs being there, found #{found.first["if"].inspect}") unless found.first["if"] == condition
        lines = found.first.fetch("run").lines.map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
        abort("#{name} must run exactly #{commands.inspect}, found #{lines.inspect}") unless lines == commands
        abort("#{name} must run before anything is built") unless steps.index(found.first) < steps.index { |step| step["run"].to_s.include?(" -- build-for-testing ") }
      end
      abort("the release tooling self-tests must run before anything is built") unless steps.index(tooling.first) < steps.index { |step| step["run"].to_s.include?(" -- build-for-testing ") }
    ' "$workflow_path"
}

[[ $# -le 1 ]] || fail "usage: test-ci-workflow-contract.sh [workflow-path]"
[[ -f "$WORKFLOW_PATH" ]] || fail "workflow is missing: $WORKFLOW_PATH"

check_workflow "$WORKFLOW_PATH"

fixture_dir="$(mktemp -d "${TMPDIR:-/tmp}/healthlog-ci-contract.XXXXXX")"
# Expand the local path now; it no longer exists when the EXIT trap runs.
# shellcheck disable=SC2064
trap "rm -rf '$fixture_dir'" EXIT

awk '{ sub(/expected="Xcode 27\.2"/, "expected=\"Xcode 26.6\""); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/stale-xcode.yml"
if check_workflow "$fixture_dir/stale-xcode.yml" >/dev/null 2>&1; then
    fail "contract accepted stale Xcode 26.6"
fi

awk '
  { print }
  !changed && /bash scripts\/lint-strict-baseline\.sh$/ {
    sub(/bash scripts\/lint-strict-baseline\.sh$/, "swiftlint lint --strict")
    print
    changed = 1
  }
' "$WORKFLOW_PATH" >"$fixture_dir/raw-strict.yml"
if check_workflow "$fixture_dir/raw-strict.yml" >/dev/null 2>&1; then
    fail "contract accepted raw swiftlint lint --strict"
fi

# 09-15 — the regression this file now also guards: the SPM step going back to
# a bare `swift build`, whose exit code is the only thing it can report and
# which was red for months with nobody reading it.
awk '{ sub(/bash scripts\/verify-spm-core-build\.sh$/, "swift build"); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/raw-spm.yml"
if check_workflow "$fixture_dir/raw-spm.yml" >/dev/null 2>&1; then
    fail "contract accepted a raw swift build in place of the SPM core-build gate"
fi

awk '{ if ($0 !~ /bash scripts\/verify-spm-core-build\.sh --self-test$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-spm-self-test.yml"
if check_workflow "$fixture_dir/no-spm-self-test.yml" >/dev/null 2>&1; then
    fail "contract accepted an SPM gate with no self-test in front of it"
fi

# U5 (1.1.1) — the visible-punctuation gate must stay in the Lint step.
awk '{ if ($0 !~ /python3 scripts\/check-visible-punctuation\.py$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-punctuation-gate.yml"
if check_workflow "$fixture_dir/no-punctuation-gate.yml" >/dev/null 2>&1; then
    fail "contract accepted a Lint step without the visible-punctuation gate"
fi

# 1.5 Z1 — the catalog format gate and its self-test must stay in the Lint step,
# in that order.
awk '{ if ($0 !~ /python3 scripts\/l10n\/check-catalog-format\.py$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-catalog-gate.yml"
if check_workflow "$fixture_dir/no-catalog-gate.yml" >/dev/null 2>&1; then
    fail "contract accepted a Lint step without the catalog format gate"
fi

awk '{ if ($0 !~ /python3 scripts\/l10n\/merge-xcstrings\.py --self-test$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-merge-self-test.yml"
if check_workflow "$fixture_dir/no-merge-self-test.yml" >/dev/null 2>&1; then
    fail "contract accepted a Lint step without the merge driver self-test"
fi

# 1.5 L10N-FINAL — the medical sign-off self-test stays in the Lint step.
awk '{ if ($0 !~ /python3 scripts\/l10n\/signoff-medical\.py --self-test$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-signoff-self-test.yml"
if check_workflow "$fixture_dir/no-signoff-self-test.yml" >/dev/null 2>&1; then
    fail "contract accepted a Lint step without the medical sign-off self-test"
fi

awk '
  /python3 scripts\/l10n\/check-catalog-format\.py --self-test$/ { held = $0; next }
  { print }
  held != "" && /python3 scripts\/l10n\/check-catalog-format\.py$/ { print held; held = "" }
' "$WORKFLOW_PATH" >"$fixture_dir/catalog-self-test-late.yml"
if check_workflow "$fixture_dir/catalog-self-test-late.yml" >/dev/null 2>&1; then
    fail "contract accepted the catalog format self-test after the live gate"
fi

# 1.5 CI-FORK — both runner paths. A fork or the public mirror landing on the
# Mac mini, everything landing on the hosted runner, an unpinned tool download
# and a hosted path without the Xcode selection must all be rejected.
awk '{ if ($0 ~ /^    runs-on: /) print "    runs-on: [self-hosted, macOS, healthlog-mini]"; else print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/forks-on-mini.yml"
if check_workflow "$fixture_dir/forks-on-mini.yml" >/dev/null 2>&1; then
    fail "contract accepted fork pull requests on the self-hosted runner"
fi

awk '{ if ($0 ~ /^    runs-on: /) print "    runs-on: xcode-27"; else print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/all-hosted.yml"
if check_workflow "$fixture_dir/all-hosted.yml" >/dev/null 2>&1; then
    fail "contract accepted private own branches on the hosted runner"
fi

awk '{ gsub(/!github\.event\.repository\.private \|\| /, ""); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/public-on-mini.yml"
if check_workflow "$fixture_dir/public-on-mini.yml" >/dev/null 2>&1; then
    fail "contract accepted the public mirror on the self-hosted runner"
fi

awk '{ if ($0 ~ /^      HEALTHLOG_RUNNER: /) print "      HEALTHLOG_RUNNER: hosted"; else print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/runner-env-drift.yml"
if check_workflow "$fixture_dir/runner-env-drift.yml" >/dev/null 2>&1; then
    fail "contract accepted HEALTHLOG_RUNNER drifting from the runs-on condition"
fi

awk '{ sub(/c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0/, ""); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/unpinned-swiftlint.yml"
if check_workflow "$fixture_dir/unpinned-swiftlint.yml" >/dev/null 2>&1; then
    fail "contract accepted a hosted swiftlint download without its checksum"
fi

awk '{ if ($0 !~ /sudo xcode-select -s/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-xcode-select.yml"
if check_workflow "$fixture_dir/no-xcode-select.yml" >/dev/null 2>&1; then
    fail "contract accepted a hosted path that never selects Xcode 27.2"
fi

# 1.5 MATRIX — the Release symbol check: dropped, without its self-test, on a
# Debug build, or limited to one runner must all be rejected.
awk '{ if ($0 !~ /bash scripts\/verify-no-strong-ios26-symbols\.sh "\/tmp/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-symbol-gate.yml"
if check_workflow "$fixture_dir/no-symbol-gate.yml" >/dev/null 2>&1; then
    fail "contract accepted a workflow without the Release symbol check"
fi

awk '{ if ($0 !~ /bash scripts\/verify-no-strong-ios26-symbols\.sh --self-test$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-symbol-self-test.yml"
if check_workflow "$fixture_dir/no-symbol-self-test.yml" >/dev/null 2>&1; then
    fail "contract accepted the symbol check without its self-test"
fi

awk '{ if ($0 ~ /-- build -configuration Release /) sub(/-configuration Release/, "-configuration Debug"); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/symbol-on-debug.yml"
if check_workflow "$fixture_dir/symbol-on-debug.yml" >/dev/null 2>&1; then
    fail "contract accepted the symbol check without a Release build"
fi

awk '
  { print }
  /- name: Release links \(no strong iOS 26 symbols\)$/ { print "        if: env.HEALTHLOG_RUNNER != '"'"'hosted'"'"'" }
' "$WORKFLOW_PATH" >"$fixture_dir/symbol-mini-only.yml"
if check_workflow "$fixture_dir/symbol-mini-only.yml" >/dev/null 2>&1; then
    fail "contract accepted the symbol check on one runner only"
fi

# One Debug compile per run: a test gate that builds again, a plain Debug build
# in front of the tests, and a missing result label must all be rejected.
awk '{ sub(/--result-label unit -- test-without-building/, "-- test"); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/unit-rebuilds.yml"
if check_workflow "$fixture_dir/unit-rebuilds.yml" >/dev/null 2>&1; then
    fail "contract accepted a unit gate that builds again"
fi

awk '{ sub(/-- build-for-testing /, "-- build "); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/plain-debug-build.yml"
if check_workflow "$fixture_dir/plain-debug-build.yml" >/dev/null 2>&1; then
    fail "contract accepted a Debug build that leaves no test products"
fi

awk '{ sub(/--result-label ui -- /, "-- "); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/ui-without-label.yml"
if check_workflow "$fixture_dir/ui-without-label.yml" >/dev/null 2>&1; then
    fail "contract accepted a UI gate that replaces the unit result bundle"
fi

# 1.7.2 — the hosted unit split: a missing part, a part 1 that skips nothing
# (it would run part 2's suites twice), a part 2 that names its suites and the
# single gate on the hosted runner must all be rejected.
awk '{ if ($0 !~ /--result-label unit-2 -- test-without-building/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-unit-part-2.yml"
if check_workflow "$fixture_dir/no-unit-part-2.yml" >/dev/null 2>&1; then
    fail "contract accepted a hosted unit run without its second part"
fi

awk '{ sub(/ \$\(cat "\$RUNNER_TEMP\/unit-part1-skips"\)$/, ""); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/unit-part-1-skips-nothing.yml"
if check_workflow "$fixture_dir/unit-part-1-skips-nothing.yml" >/dev/null 2>&1; then
    fail "contract accepted a hosted unit part 1 that skips nothing"
fi

awk '{ sub(/-only-testing:HealthLogTests \$\(cat "\$RUNNER_TEMP\/unit-part2-skips"\)$/, "$(cat \"$RUNNER_TEMP\/unit-part2-selectors\")"); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/unit-part-2-names-suites.yml"
if check_workflow "$fixture_dir/unit-part-2-names-suites.yml" >/dev/null 2>&1; then
    fail "contract accepted a hosted unit part 2 that names its suites"
fi

awk '
  prev ~ /- name: Test — unit \(iOS Simulator\)$/ && /^        if: / { prev = $0; next }
  { print; prev = $0 }
' "$WORKFLOW_PATH" >"$fixture_dir/single-unit-on-hosted.yml"
if check_workflow "$fixture_dir/single-unit-on-hosted.yml" >/dev/null 2>&1; then
    fail "contract accepted the single unit gate on the hosted runner"
fi

# The documentation shortcut: an app job that is skipped for more than
# documentation, a verdict that can be skipped, that accepts a failed or a
# skipped app job, or that no longer checks the documentation, and a hosted
# build with all cores must be rejected.
reject_mutation() {
    local label="$1" script="$2"
    awk "$script" "$WORKFLOW_PATH" >"$fixture_dir/mutation.yml"
    ! cmp -s "$WORKFLOW_PATH" "$fixture_dir/mutation.yml" || fail "mutation changed nothing: $label"
    if check_workflow "$fixture_dir/mutation.yml" >/dev/null 2>&1; then
        fail "contract accepted $label"
    fi
}
reject_mutation "an app job that never runs" '{ sub(/if: needs\.changes\.outputs\.docs_only != .true.$/, "if: false"); print }'
reject_mutation "a verdict that can be skipped" '/^  build-test:/ { inside = 1 } inside && /^    if: always\(\)$/ { inside = 0; next } { print }'
reject_mutation "a verdict that accepts any app result" '{ sub(/success\/false\/success\)/, "success/false/*)"); print }'
reject_mutation "a verdict that only warns" '/::error::changes: / { sub(/; exit 1 ;;$/, " ;;") } { print }'
reject_mutation "a verdict without the documentation checks" '!/python3 scripts\/check-docs\.py$/ { print }'
reject_mutation "a path decision that is always documentation" '{ sub(/\*\) docs_only=false ;;/, "*) docs_only=true ;;"); print }'
reject_mutation "a hosted build with all cores" '{ sub(/-jobs 2/, ""); print }'

# The producer's static gates stay in CI, each behind its self-test.
awk '{ if ($0 !~ /^ *scripts\/check-missing-strings\.sh$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-missing-strings-gate.yml"
if check_workflow "$fixture_dir/no-missing-strings-gate.yml" >/dev/null 2>&1; then
    fail "contract accepted a Lint step without the string reference gate"
fi

awk '{ if ($0 !~ /bash scripts\/verify-function-body-baseline\.sh --self-test$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-function-body-self-test.yml"
if check_workflow "$fixture_dir/no-function-body-self-test.yml" >/dev/null 2>&1; then
    fail "contract accepted the function body ledger without its self-test"
fi

awk '{ sub(/run: bash scripts\/verify-sources-wired\.sh$/, "run: true"); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-citation-wiring.yml"
if check_workflow "$fixture_dir/no-citation-wiring.yml" >/dev/null 2>&1; then
    fail "contract accepted a citation wiring step that checks nothing"
fi

awk '{ if ($0 !~ /bash scripts\/test-release\.sh$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-release-self-test.yml"
if check_workflow "$fixture_dir/no-release-self-test.yml" >/dev/null 2>&1; then
    fail "contract accepted a workflow without the release tooling self-test"
fi

# The gates that ran nowhere until 1.7 stay in, and stay behind their inputs.
awk '{ if ($0 !~ /python3 scripts\/verify-release-ui-manifest\.py$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-ui-manifest.yml"
if check_workflow "$fixture_dir/no-ui-manifest.yml" >/dev/null 2>&1; then
    fail "contract accepted a workflow without the release UI manifest gate"
fi

awk '{ if ($0 !~ /bash scripts\/test-candidate-manifest\.sh$/) print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-candidate-self-test.yml"
if check_workflow "$fixture_dir/no-candidate-self-test.yml" >/dev/null 2>&1; then
    fail "contract accepted a workflow without the candidate core self-test"
fi

awk '{ sub(/run: bash scripts\/scan-tracked-secrets\.sh$/, "run: true"); print }' \
    "$WORKFLOW_PATH" >"$fixture_dir/no-secret-scan.yml"
if check_workflow "$fixture_dir/no-secret-scan.yml" >/dev/null 2>&1; then
    fail "contract accepted a secret scan step that scans nothing"
fi

printf 'ci-workflow-contract: PASS\n'
