// vtest vflags: -ownership
module pipeline

import discover
import image
import ir

fn test_pipeline_abi_direction_flag_does_not_constrain_generic_machine_optimization() {
	for explicit_std in [false, true] {
		bytes := if explicit_std { [u8(0xfd), 0xac, 0xfc, 0xc3] } else { [u8(0xac), 0xc3] }
		img := image.Image{
			arch:     .x86_64
			entry:    0x1000
			data:     bytes.clone()
			mappings: [image.Mapping{ va: 0x1000, size: u64(bytes.len), file_size: u64(bytes.len), readable: true, executable: true }]
		}
		program := discover.discover(&img, &discover.Options{ gap_scan: false, pointer_scan: false })!
		s := Session{ img: img, program: program }
		raw := s.lifted(0, false)!
		mut generic := raw.clone()
		ir.optimize(mut generic)!
		prepared := s.lifted(0, true)!
		mut registers := []u64{len: ir.register_count}
		registers[4] = 0x3000
		registers[6] = 0x2000
		registers[22] = 1
		memory := {
			u64(0x2000): u8(7)
		}
		general := ir.evaluate(&generic, &registers, &memory, 1000)!
		assert general.registers[6] == 0x1fff
		// Only the pipeline uses the ABI premise. An explicit STD before LODS
		// remains effective, and CLD restores the ABI state before return.
		registers[22] = 0
		before := ir.evaluate(&raw, &registers, &memory, 1000)!
		after := ir.evaluate(&prepared, &registers, &memory, 1000)!
		assert after.registers[6] == if explicit_std { u64(0x1fff) } else { u64(0x2001) }
		assert after.registers[6] == before.registers[6]
		assert after.return_value == before.return_value
		assert after.registers[22] == 0
		assert !prepared.insts.any(it.op == .entry_reg && it.reg == 22)
	}
}
