module main

import json2

const codex_translation_initialize = '{"id":1,"method":"initialize","params":{"clientInfo":{"name":"decomp","version":"1"},"capabilities":{"experimentalApi":true}}}\n'

struct CodexTranslation {
mut:
	request       string
	thread_id     string
	message_id    string
	summary_id    string
	summary_index int
	answer        string
	completed     bool
}

struct CodexTranslationEvent {
	id     int
	method string
	result CodexTranslationReply
	params CodexTranslationNotification
	error  CodexTranslationError
}

struct CodexTranslationReply {
	config CodexTranslationConfig
	thread CodexTranslationThread
}

struct CodexTranslationConfig {
	mcp_servers map[string]CodexMcpServer
}

struct CodexMcpServer {
	enabled bool
}

struct CodexTranslationThread {
	id string
}

struct CodexTranslationNotification {
	thread_id     string @[json: 'threadId']
	item_id       string @[json: 'itemId']
	summary_index int    @[json: 'summaryIndex']
	delta         string
	item          CodexTranslationItem
	turn          CodexTranslationTurn
	error         CodexTranslationError
}

struct CodexTranslationItem {
	kind string @[json: 'type']
	id   string
	text string
}

struct CodexTranslationTurn {
	status string
	items  []CodexTranslationItem
	error  CodexTranslationError
}

struct CodexTranslationError {
	code    int
	message string
}

fn (mut stream TranslationStream) read_codex(line string) ! {
	event := json2.decode[CodexTranslationEvent](line) or { return }
	if event.method == '' {
		stream.read_codex_reply(event)!
		return
	}
	params := event.params
	if stream.codex.thread_id == '' || params.thread_id != stream.codex.thread_id {
		return
	}
	match event.method {
		'item/agentMessage/delta' {
			if stream.codex.message_id != params.item_id {
				stream.code.clear()
				stream.codex.message_id = params.item_id
			}
			stream.append_code(params.delta)!
		}
		'item/reasoning/summaryTextDelta' {
			if stream.codex.summary_id != params.item_id || stream.codex.summary_index != params.summary_index {
				stream.summary = ''
				stream.codex.summary_id = params.item_id
				stream.codex.summary_index = params.summary_index
			}
			if stream.summary.len + params.delta.len <= translation_error_limit {
				stream.summary += params.delta
				stream.changed = true
			}
		}
		'item/completed' {
			if params.item.kind == 'agentMessage' {
				stream.codex.answer = params.item.text
				stream.codex.message_id = params.item.id
				stream.code.clear()
				stream.append_code(params.item.text)!
			}
		}
		'turn/completed' {
			if params.turn.status != 'completed' {
				for detail in [params.turn.error.message, stream.detail] {
					if detail != '' {
						return error(detail)
					}
				}
				return error('Codex ended the translation with status ${params.turn.status}.')
			}
			for item in params.turn.items {
				if item.kind == 'agentMessage' {
					if item.text.len > translation_output_limit {
						return stream.output_limit_error()
					}
					stream.codex.answer = item.text
				}
			}
			stream.codex.completed = true
		}
		'error' { stream.detail = params.error.message }
		else {}
	}
}

fn (mut stream TranslationStream) read_codex_reply(event CodexTranslationEvent) ! {
	if event.id in [1, 2, 3, 4] && event.error.code != 0 {
		return error('Codex App Server: ${event.error.message}')
	}
	match event.id {
		1 {
			stream.codex.request = '{"method":"initialized"}\n{"id":2,"method":"config/read","params":{}}\n'
		}
		2 {
			// Keep the selected login and disable configured MCP servers for this thread.
			mut servers := map[string]CodexMcpServer{}
			for name, _ in event.result.config.mcp_servers {
				servers[name] = CodexMcpServer{ enabled: false }
			}
			config := json2.encode(CodexTranslationConfig{ mcp_servers: servers })
			model := json2.encode(stream.model)
			stream.codex.request = '{"id":3,"method":"thread/start","params":{"model":${model},' +
				'"modelProvider":"openai","approvalPolicy":"never","sandbox":"read-only",' +
				'"ephemeral":true,"environments":[],"config":${config},"developerInstructions":"",' +
				'"baseInstructions":"Rewrite decompiled functions in C and return only the rewritten C code."}}\n'
		}
		3 {
			if event.result.thread.id == '' {
				return error('Codex App Server did not create a translation thread.')
			}
			stream.codex.thread_id = event.result.thread.id
			thread_id := json2.encode(stream.codex.thread_id)
			prompt := json2.encode(stream.prompt)
			stream.codex.request = '{"id":4,"method":"turn/start","params":{"threadId":${thread_id},' +
				'"summary":"auto","input":[{"type":"text","text":${prompt}}]}}\n'
		}
		else {}
	}
}
