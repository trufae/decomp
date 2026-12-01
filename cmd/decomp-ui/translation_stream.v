module main

import json2
import os
import strings

// A JSON event can contain an escaped copy of the entire answer.
const translation_event_limit = 8 * translation_output_limit

struct TranslationStream {
	provider TranslationProvider
mut:
	line    strings.Builder = strings.new_builder(4096)
	code    strings.Builder = strings.new_builder(4096)
	summary string
	detail  string
	reply   ClaudeTranslationEvent
	changed bool
}

struct CodexTranslationEvent {
	kind    string @[json: 'type']
	item    CodexTranslationItem
	error   CodexTranslationError
	message string
}

struct CodexTranslationItem {
	kind string @[json: 'type']
	text string
}

struct CodexTranslationError {
	message string
}

struct ClaudeTranslationEvent {
	kind               string @[json: 'type']
	parent_tool_use_id ?string
	event              ClaudeTranslationDelta
	result             string
	is_error           bool
	errors             []string
}

struct ClaudeTranslationDelta {
	kind  string @[json: 'type']
	delta ClaudeTextDelta
}

struct ClaudeTextDelta {
	kind string @[json: 'type']
	text string
}

fn (mut stream TranslationStream) feed(chunk string) ! {
	for start := 0; start < chunk.len; {
		end := chunk.index_after('\n', start) or { chunk.len }
		if stream.line.len + end - start > translation_event_limit {
			return stream.output_limit_error()
		}
		stream.line.write_string(chunk[start..end])
		if end < chunk.len {
			stream.finish_line()!
		}
		start = end + 1
	}
}

fn (mut stream TranslationStream) finish_line() ! {
	if stream.line.len == 0 {
		return
	}
	line := stream.line.str()
	match stream.provider {
		.codex { stream.read_codex(line)! }
		.claude { stream.read_claude(line)! }
	}
}

fn (mut stream TranslationStream) read_codex(line string) ! {
	event := json2.decode[CodexTranslationEvent](line) or { return }
	match event.kind {
		'item.completed' {
			if event.item.kind == 'agent_message' && event.item.text != '' {
				stream.code.clear()
				stream.append_code(event.item.text)!
			} else if event.item.kind == 'reasoning' && event.item.text != '' {
				stream.summary = event.item.text
				stream.changed = true
			}
		}
		'turn.failed' { stream.detail = event.error.message }
		'error' { stream.detail = event.message }
		else {}
	}
}

fn (mut stream TranslationStream) read_claude(line string) ! {
	event := json2.decode[ClaudeTranslationEvent](line) or { return }
	if event.kind == 'stream_event' && event.parent_tool_use_id == none {
		if event.event.kind == 'message_start' && stream.code.len > 0 {
			stream.code.clear()
			stream.changed = true
		} else if event.event.kind == 'content_block_delta' && event.event.delta.kind == 'text_delta' {
			stream.append_code(event.event.delta.text)!
		}
	} else if event.kind == 'result' {
		stream.reply = event
		if event.is_error {
			stream.detail = if event.result != '' { event.result } else { event.errors.join('\n') }
		} else {
			stream.code.clear()
			stream.append_code(event.result)!
		}
	}
}

fn (mut stream TranslationStream) append_code(text string) ! {
	if stream.code.len + text.len > translation_output_limit {
		return stream.output_limit_error()
	}
	stream.code.write_string(text)
	stream.changed = true
}

fn (stream &TranslationStream) output_limit_error() IError {
	return error('${stream.provider.label()} returned too much output.')
}

fn (mut stream TranslationStream) preview() TranslationResult {
	stream.changed = false
	code := unwrap_translation(stream.code.spart(0, stream.code.len), true)
	return TranslationResult{
		document: CodeDocument{ text: code }
		note:     stream.summary
	}
}

fn (stream &TranslationStream) final_code(exit_code int, output_path string, stderr string) !string {
	if exit_code != 0 || stream.reply.is_error {
		for detail in [stream.detail, stderr] {
			if detail.trim_space() != '' {
				return error(detail.trim_space())
			}
		}
		if exit_code != 0 {
			return error('${stream.provider.label()} exited with status ${exit_code}.')
		}
		return error('Claude reported a translation error.')
	}
	mut response := stream.reply.result
	if stream.provider == .codex {
		if os.file_size(output_path) > translation_output_limit {
			return stream.output_limit_error()
		}
		response = os.read_file(output_path) or { '' }
	}
	code := unwrap_translation(response, false)
	if code == '' {
		return error('No translated code returned.')
	}
	return code
}

fn unwrap_translation(response string, partial bool) string {
	code := response.trim_space()
	closed_fence := code.ends_with('\n```')
	if code.starts_with('```') && (partial || closed_fence) {
		start := code.index('\n') or { return if partial { '' } else { code } }
		end := if closed_fence { code.len - 3 } else { code.len }
		return code[start + 1..end].trim_space()
	}
	return code
}
