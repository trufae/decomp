module main

import os
import rand
import time

fn test_discovers_fusecode_accounts_and_uses_the_selected_credentials() {
	home := os.join_path(os.temp_dir(), 'decomp-accounts-test-${rand.uuid_v4()}')
	defer {
		os.rmdir_all(home) or {}
	}
	codex := os.join_path(home, '.fusecode', 'codex-accounts')
	claude := os.join_path(home, '.fusecode', 'claude-accounts')
	for folder in [os.join_path(codex, '1'), os.join_path(codex, 'work'),
		os.join_path(codex, 'unused'), os.join_path(claude, 'team')] {
		os.mkdir_all(folder) or { panic(err) }
	}
	os.write_file(os.join_path(codex, '1', 'auth.json'), '{}') or { panic(err) }
	os.write_file(os.join_path(codex, 'work', 'api-key'), 'test-work-key\n') or { panic(err) }
	os.write_file(os.join_path(claude, 'team', 'api-key'), 'test-team-key\n') or { panic(err) }
	accounts := discover_translation_accounts(home)
	assert accounts.map(it.id()) == ['codex:', 'codex:1', 'codex:work', 'claude:', 'claude:team']
	inherited := {
		'CODEX_HOME':              'default-codex'
		'CODEX_API_KEY':           'default-codex-key'
		'CLAUDE_CONFIG_DIR':       'default-claude'
		'ANTHROPIC_API_KEY':       'default-claude-key'
		'CLAUDE_CODE_OAUTH_TOKEN': 'default-claude-token'
	}
	default_codex := translation_environment(accounts[0], inherited)
	assert default_codex['CODEX_HOME'] == os.abs_path('default-codex')
	assert default_codex['OPENAI_API_KEY'] == 'default-codex-key'
	login_codex := translation_environment(accounts[1], inherited)
	assert login_codex['CODEX_HOME'] == os.join_path(codex, '1')
	assert 'CODEX_API_KEY' !in login_codex
	work_codex := translation_environment(accounts[2], inherited)
	assert work_codex['CODEX_HOME'] == os.join_path(codex, 'work')
	assert work_codex['OPENAI_API_KEY'] == 'test-work-key'
	team_claude := translation_environment(accounts[4], inherited)
	assert team_claude['CLAUDE_CONFIG_DIR'] == os.join_path(claude, 'team')
	assert team_claude['ANTHROPIC_API_KEY'] == 'test-team-key'
	assert 'CLAUDE_CODE_OAUTH_TOKEN' !in team_claude
	assert inherited['CODEX_API_KEY'] == 'default-codex-key'
}

fn test_translation_reads_provider_output_and_reports_errors() {
	$if !windows {
		bin := os.join_path(os.temp_dir(), 'decomp-provider-test-${rand.uuid_v4()}')
		inherited := os.environ()
		os.mkdir(bin, mode: 0o700) or { panic(err) }
		defer {
			os.setenv('PATH', inherited['PATH'], true)
			if prior := inherited['DECOMP_TRANSLATION_PROXY'] {
				os.setenv('DECOMP_TRANSLATION_PROXY', prior, true)
			} else {
				os.unsetenv('DECOMP_TRANSLATION_PROXY')
			}
			os.rmdir_all(bin) or {}
		}
		os.setenv('PATH', bin + os.path_delimiter + inherited['PATH'], true)
		os.setenv('DECOMP_TRANSLATION_PROXY', 'http://proxy.example:8080', true)
		codex := os.join_path(bin, 'codex')
		claude := os.join_path(bin, 'claude')
		fixture := r'#!/bin/sh
check_model() {
  expected="$1"
  shift
  while [ "$#" -gt 1 ]; do
    if [ "$1" = "--model" ]; then
      [ "$2" = "$expected" ]
      return
    fi
    shift
  done
  return 1
}
[ "$HTTPS_PROXY" = "http://proxy.example:8080" ] && [ "$https_proxy" = "$HTTPS_PROXY" ] &&
  [ "$ALL_PROXY" = "$HTTPS_PROXY" ] && [ "$NO_PROXY" = "$no_proxy" ] || exit 4
case ",$NO_PROXY," in
  *,localhost,127.0.0.1,::1,*) ;;
  *) exit 5 ;;
esac
case "$(cat)" in
  *"return 73;"*) ;;
  *) echo "missing function on stdin" >&2; exit 2 ;;
esac
'
		os.write_file(codex, fixture + r'check_model gpt-6.2-sol "$@" || exit 6
while [ "$1" != "--output-last-message" ]; do
  [ "$#" -gt 0 ] || exit 3
  shift
done
printf "int answer(void) { return 73; }\n" > "$2"
echo "provider progress"
') or { panic(err) }
		os.write_file(claude, fixture + r'check_model opus "$@" || exit 6
cat <<\JSON
{"result":"```c\nint answer(void) { return 73; }\n```","is_error":false}
JSON
') or { panic(err) }
		for executable in [codex, claude] {
			os.chmod(executable, 0o700) or { panic(err) }
		}
		for provider in [TranslationProvider.codex, .claude] {
			account := TranslationAccount{ provider: provider }
			model := if provider == .codex { 'gpt-6.2-sol' } else { 'opus' }
			cancel := chan bool{}
			code := run_translation(account, model, 'int FUN(void) { return 73; }', cancel) or {
				panic(err)
			}
			assert code == 'int answer(void) { return 73; }'
			cancel.close()
		}
		os.write_file(claude, '#!/bin/sh\nexec sleep 30\n') or { panic(err) }
		cancel := chan bool{}
		worker := spawn fn [cancel] () {
			time.sleep(150 * time.millisecond)
			cancel.close()
		}()
		if _ := run_translation(TranslationAccount{ provider: .claude }, 'sonnet', 'return 73;', cancel) {
			panic('Expected cancellation')
		} else {
			assert err.msg() == 'Translation cancelled.'
		}
		worker.wait()
	}
	if _ := read_translation(.claude, 1, '', '{"result":"Sign in required","is_error":true}', '') {
		panic('Expected an authentication error')
	} else {
		assert err.msg() == 'Sign in required'
	}
}
