// SPDX-License-Identifier: MIT
module project

import os

fn replace_annotation_log(from &string, to &string) ! {
	os.rename(*from, *to)!
}
