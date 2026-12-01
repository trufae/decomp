module main

$if !ui2_custom_rendering ? {
	import ui2

	#include "@VMODROOT/cmd/decomp-ui/memory_search_keys_darwin.h"

	fn C.decomp_install_memory_search_keys(callback fn (int) int)

	fn install_memory_search_keys(_ voidptr) {
		C.decomp_install_memory_search_keys(dispatch_appkit_memory_search_key)
	}

	fn dispatch_appkit_memory_search_key(key int) int {
		code := match key {
			1 { ui2.KeyCode.s }
			36 { ui2.KeyCode.enter }
			76 { ui2.KeyCode.kp_enter }
			else { return 0 }
		}
		mut app := unsafe { workbench }
		return int(app.handle_memory_search_key(ui2.KeyEvent{ code: code }))
	}
}
