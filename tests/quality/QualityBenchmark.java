// Export automatic discovery before reading reference-address filters.
// This script does not create functions or import reference prototypes.
// @category Benchmark

import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.util.headless.HeadlessScript;
import ghidra.framework.Application;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressRange;
import ghidra.program.model.address.AddressRangeIterator;
import ghidra.program.model.block.BasicBlockModel;
import ghidra.program.model.block.CodeBlock;
import ghidra.program.model.block.CodeBlockIterator;
import ghidra.program.model.block.CodeBlockReference;
import ghidra.program.model.block.CodeBlockReferenceIterator;
import ghidra.program.model.lang.Register;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.FunctionIterator;
import ghidra.program.model.listing.Instruction;
import ghidra.program.model.listing.InstructionIterator;
import ghidra.program.model.pcode.FunctionPrototype;
import ghidra.program.model.pcode.HighFunction;
import ghidra.program.model.pcode.HighSymbol;
import ghidra.program.model.pcode.JumpTable;
import ghidra.program.model.pcode.PcodeOp;
import ghidra.program.model.scalar.Scalar;
import ghidra.program.model.symbol.FlowType;
import ghidra.program.model.lang.OperandType;

public class QualityBenchmark extends HeadlessScript {
    private static Map<String, Object> map(Object... values) {
        Map<String, Object> result = new LinkedHashMap<>();
        for (int i = 0; i < values.length; i += 2) {
            result.put((String) values[i], values[i + 1]);
        }
        return result;
    }

    private static String addr(Address address) {
        return "0x" + Long.toUnsignedString(address.getOffset(), 16);
    }

    private static String after(Address address) {
        // All corpus targets use ordinary 64-bit executable mappings. Refuse
        // the unrepresentable 2^64 endpoint rather than wrapping it to zero.
        if (address.getOffset() == -1L) {
            throw new IllegalArgumentException("range ends at the last 64-bit address");
        }
        return "0x" + Long.toUnsignedString(address.getOffset() + 1, 16);
    }

    private static String quote(String value) {
        StringBuilder result = new StringBuilder("\"");
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            switch (c) {
                case '"': result.append("\\\""); break;
                case '\\': result.append("\\\\"); break;
                case '\n': result.append("\\n"); break;
                case '\r': result.append("\\r"); break;
                case '\t': result.append("\\t"); break;
                default:
                    if (c < 0x20) result.append(String.format("\\u%04x", (int)c));
                    else result.append(c);
            }
        }
        return result.append('"').toString();
    }

    private static String json(Object value) {
        if (value == null) return "null";
        if (value instanceof String) return quote((String) value);
        if (value instanceof Number || value instanceof Boolean) return value.toString();
        if (value instanceof Map<?, ?>) {
            List<String> pairs = new ArrayList<>();
            for (Map.Entry<?, ?> pair : ((Map<?, ?>) value).entrySet()) {
                pairs.add(quote(pair.getKey().toString()) + ":" + json(pair.getValue()));
            }
            return "{" + String.join(",", pairs) + "}";
        }
        if (value instanceof Iterable<?>) {
            List<String> values = new ArrayList<>();
            for (Object element : (Iterable<?>) value) values.add(json(element));
            return "[" + String.join(",", values) + "]";
        }
        throw new IllegalArgumentException("unsupported JSON value " + value.getClass());
    }

    private static void writeJson(Path path, Object value) throws Exception {
        Path temporary = path.resolveSibling(path.getFileName().toString() + ".tmp");
        Files.writeString(temporary, json(value) + "\n");
        Files.move(temporary, path, StandardCopyOption.REPLACE_EXISTING);
    }

    private Map<String, Object> discovery(Function function) {
        List<Object> ranges = new ArrayList<>();
        AddressRangeIterator iterator = function.getBody().getAddressRanges();
        while (iterator.hasNext()) {
            AddressRange range = iterator.next();
            ranges.add(map("start", addr(range.getMinAddress()), "end", after(range.getMaxAddress())));
        }
        return map("address", addr(function.getEntryPoint()), "name", function.getName(),
            "size", function.getBody().getNumAddresses(), "ranges", ranges,
            "range_source", "automatic_function_body", "thunk", function.isThunk());
    }

    private List<Map<String, Object>> instructions(Function function) throws Exception {
        List<Map<String, Object>> result = new ArrayList<>();
        InstructionIterator iterator = currentProgram.getListing().getInstructions(function.getBody(), true);
        while (iterator.hasNext()) {
            monitor.checkCancelled();
            Instruction instruction = iterator.next();
            StringBuilder bytes = new StringBuilder();
            for (byte value : instruction.getBytes()) bytes.append(String.format("%02x", value & 0xff));
            List<Object> operands = new ArrayList<>();
            List<String> forms = new ArrayList<>();
            for (int index = 0; index < instruction.getNumOperands(); index++) {
                int kind = instruction.getOperandType(index);
                Register register = instruction.getRegister(index);
                Scalar scalar = instruction.getScalar(index);
                String name = register != null ? "reg" : OperandType.isScalar(kind) ? "imm"
                    : OperandType.isAddress(kind) ? "address" : "memory_or_compound";
                Integer width = null;
                if (register != null) width = register.getBitLength();
                else if (scalar != null) width = scalar.bitLength();
                operands.add(map("kind", name, "width", width, "visible", true,
                    "value", instruction.getDefaultOperandRepresentation(index)));
                forms.add(name + ":" + (width == null ? "?" : width));
            }
            boolean unknown = false;
            Set<String> opaque = new LinkedHashSet<>();
            for (PcodeOp operation : instruction.getPcode()) {
                if (operation.getOpcode() == PcodeOp.UNIMPLEMENTED) unknown = true;
                if (operation.getOpcode() == PcodeOp.CALLOTHER) {
                    int id = (int) operation.getInput(0).getOffset();
                    String name = currentProgram.getLanguage().getUserDefinedOpName(id);
                    opaque.add(name == null ? "userop_" + id : name);
                }
            }
            result.add(map("address", addr(instruction.getAddress()), "status", "ok",
                "text", instruction.toString(), "mnemonic", instruction.getMnemonicString(),
                "bytes", bytes.toString(), "hex", bytes.toString(), "size", instruction.getLength(),
                "length", instruction.getLength(), "operands", operands,
                "encoding", currentProgram.getLanguageID().toString(),
                "form", currentProgram.getLanguageID() + "||" + instruction.getMnemonicString()
                    + "|" + String.join(",", forms),
                "unknown", unknown, "unknown_effects", unknown,
                "opaque_operations", new ArrayList<>(opaque),
                "semantics_source", "instruction p-code; not independently executed"));
        }
        return result;
    }

    private static String edgeKind(FlowType flow, Function source, Address target, Function targetFunction) {
        if (flow.isCall()) return flow.isComputed() ? "indirect_call" : "call";
        if (flow.isFallthrough()) return "fallthrough";
        if (flow.isConditional()) return "taken";
        if (flow.isJump() && !source.getBody().contains(target) && targetFunction != null
                && target.equals(targetFunction.getEntryPoint())) return "tail_call";
        return flow.isComputed() ? "computed_jump" : "jump";
    }

    private Map<String, Object> cfg(Function function, HighFunction high) throws Exception {
        List<Object> blocks = new ArrayList<>();
        List<Object> edges = new ArrayList<>();
        List<Object> switches = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        BasicBlockModel model = new BasicBlockModel(currentProgram);
        CodeBlockIterator iterator = model.getCodeBlocksContaining(function.getBody(), monitor);
        while (iterator.hasNext()) {
            CodeBlock block = iterator.next();
            List<Object> listing = new ArrayList<>();
            Instruction last = null;
            InstructionIterator instructions = currentProgram.getListing().getInstructions(block, true);
            while (instructions.hasNext()) {
                Instruction instruction = instructions.next();
                if (!function.getBody().contains(instruction.getAddress())) continue;
                listing.add(map("address", addr(instruction.getAddress()), "text", instruction.toString()));
                last = instruction;
                if (instruction.getFlowType().isCall()) {
                    for (Address target : instruction.getFlows()) {
                        if (!target.isMemoryAddress()) continue;
                        String kind = instruction.getFlowType().isComputed() ? "indirect_call" : "call";
                        String key = addr(block.getFirstStartAddress()) + ":" + addr(target) + ":" + kind;
                        if (seen.add(key)) edges.add(map("from", addr(block.getFirstStartAddress()),
                            "to", addr(target), "kind", kind, "outside", !function.getBody().contains(target),
                            "case_index", null));
                    }
                }
            }
            if (last == null) continue;
            blocks.add(map("address", addr(block.getFirstStartAddress()), "end_address", after(last.getMaxAddress()),
                "end", last.getFlowType().toString(), "unresolved", last.getFlowType().isComputed()
                    && last.getFlowType().isJump() && last.getFlows().length == 0, "instructions", listing));
            CodeBlockReferenceIterator references = block.getDestinations(monitor);
            while (references.hasNext()) {
                CodeBlockReference reference = references.next();
                Address target = reference.getDestinationAddress();
                if (target == null || !target.isMemoryAddress()) continue;
                String kind = edgeKind(reference.getFlowType(), function, target, getFunctionAt(target));
                String key = addr(block.getFirstStartAddress()) + ":" + addr(target) + ":" + kind;
                if (seen.add(key)) edges.add(map("from", addr(block.getFirstStartAddress()), "to", addr(target),
                    "kind", kind, "outside", !function.getBody().contains(target), "case_index", null));
            }
        }
        if (high != null && high.getJumpTables() != null) {
            for (JumpTable table : high.getJumpTables()) {
                Address[] cases = table.getCases();
                Integer[] labels = table.getLabelValues();
                if (cases == null) continue;
                List<Object> targets = new ArrayList<>();
                List<Object> values = new ArrayList<>();
                for (int index = 0; index < cases.length; index++) {
                    targets.add(addr(cases[index]));
                    values.add(labels != null && index < labels.length ? labels[index] : null);
                }
                // A high-level switch may include the guard's default target.
                // It is not an edge from the indirect machine jump. Keep this
                // metadata separate from the listing's actual flow references.
                switches.add(map("address", addr(table.getSwitchAddress()), "targets", targets,
                    "case_values", values, "source", "decompiler high-level switch metadata"));
            }
        }
        return map("status", "ok", "address", addr(function.getEntryPoint()), "name", function.getName(),
            "blocks", blocks, "edges", edges, "switches", switches);
    }

    private Map<String, Object> signature(DecompileResults result) {
        HighFunction high = result.getHighFunction();
        if (high == null) return map("text", result.getDecompiledFunction().getSignature(),
            "source", "decompiler_text", "params", new ArrayList<>(), "result", null);
        FunctionPrototype prototype = high.getFunctionPrototype();
        List<Object> parameters = new ArrayList<>();
        for (int index = 0; index < prototype.getNumParams(); index++) {
            HighSymbol parameter = prototype.getParam(index);
            parameters.add(map("position", index, "name", parameter.getName(),
                "type", parameter.getDataType().getDisplayName(), "size", parameter.getSize(),
                "location", parameter.getStorage().toString()));
        }
        return map("text", result.getDecompiledFunction().getSignature(), "source", "decompiler_high_function",
            "params", parameters, "result", map("type", prototype.getReturnType().getDisplayName(),
                "void", prototype.getReturnType().getLength() == 0,
                "location", prototype.getReturnStorage() == null ? null : prototype.getReturnStorage().toString()),
            "convention", prototype.getModelName());
    }

    private List<Object> variables(HighFunction high) {
        List<Object> variables = new ArrayList<>();
        if (high == null) return variables;
        Iterator<HighSymbol> iterator = high.getLocalSymbolMap().getSymbols();
        while (iterator.hasNext()) {
            HighSymbol symbol = iterator.next();
            if (symbol.isParameter()) continue;
            variables.add(map("name", symbol.getName(), "type", symbol.getDataType().getDisplayName(),
                "size", symbol.getSize(), "location", symbol.getStorage().toString(),
                "stack", symbol.getStorage().isStackStorage(),
                "offset", symbol.getStorage().isStackStorage() ? symbol.getStorage().getStackOffset() : null));
        }
        return variables;
    }

    private Map<String, Object> observe(DecompInterface decompiler, Function function,
            Path output, int timeout) throws Exception {
        String entry = addr(function.getEntryPoint());
        Map<String, Object> row = map("address", entry, "name", function.getName(), "requested", true);
        long started = System.nanoTime();
        DecompileResults result = decompiler.decompileFunction(function, timeout, monitor);
        row.put("decompile_seconds", (System.nanoTime() - started) / 1e9);
        if (result.decompileCompleted() && result.getDecompiledFunction() != null) {
            row.put("status", "ok");
            String text = result.getDecompiledFunction().getC();
            row.put("text", text);
            Path textPath = output.resolve("functions").resolve(entry.substring(2) + ".c");
            Files.writeString(textPath, text);
            row.put("text_path", textPath.toAbsolutePath().toString());
            row.put("signature", signature(result));
            row.put("variables", variables(result.getHighFunction()));
            row.put("frame_slots", variables(result.getHighFunction()).stream()
                .filter(value -> Boolean.TRUE.equals(((Map<?, ?>) value).get("stack"))).toList());
            started = System.nanoTime();
            DecompileResults repeated = decompiler.decompileFunction(function, timeout, monitor);
            double elapsed = (System.nanoTime() - started) / 1e9;
            if (repeated.decompileCompleted() && repeated.getDecompiledFunction() != null) {
                row.put("warm_decompile", map("status", "ok", "seconds", elapsed,
                    "text_identical", text.equals(repeated.getDecompiledFunction().getC())));
            } else {
                row.put("warm_decompile", map("status", repeated.isTimedOut() ? "timeout" : "failed",
                    "seconds", elapsed, "reason", repeated.getErrorMessage()));
            }
        } else {
            row.put("status", result.isTimedOut() ? "timeout" : "failed");
            row.put("reason", result.getErrorMessage());
        }
        row.put("diagnostics", Collections.singletonList(result.getErrorMessage()));
        try {
            List<Map<String, Object>> instructions = instructions(function);
            row.put("instructions", instructions);
            row.put("instructions_status", "ok");
            row.put("unknown_effects", instructions.stream()
                .filter(instruction -> Boolean.TRUE.equals(instruction.get("unknown_effects"))).count());
            row.put("opaque_effects", instructions.stream()
                .filter(instruction -> !((List<?>) instruction.get("opaque_operations")).isEmpty()).count());
        } catch (Exception error) {
            row.put("instructions_status", "failed");
            row.put("instructions_error", error.toString());
            row.put("unknown_effects", null);
            row.put("opaque_effects", null);
        }
        try {
            row.put("cfg", cfg(function, result.getHighFunction()));
        } catch (Exception error) {
            row.put("cfg", map("status", "failed", "reason", error.toString()));
        }
        return row;
    }

    @Override
    public void run() throws Exception {
        String[] args = getScriptArgs();
        Path output = Path.of(args[0]);
        Files.createDirectories(output.resolve("functions"));
        int timeout = Integer.parseInt(args[2]);
        int limit = Integer.parseInt(args[3]);
        List<Function> functions = new ArrayList<>();
        List<Object> discovered = new ArrayList<>();
        FunctionIterator iterator = currentProgram.getFunctionManager().getFunctions(true);
        while (iterator.hasNext()) {
            monitor.checkCancelled();
            Function function = iterator.next();
            if (function.isExternal()) continue;
            functions.add(function);
            discovered.add(discovery(function));
        }
        boolean completed = !analysisTimeoutOccurred();
        // This file is committed BEFORE inspecting the reference filter.
        writeJson(output.resolve("discovery.json"), map("status", completed ? "ok" : "timeout",
            "complete", completed, "total", discovered.size(), "functions", discovered));
        List<String> filter = Files.readAllLines(Path.of(args[1]));
        boolean all = filter.contains("*");
        Set<String> requested = new HashSet<>(filter);
        DecompInterface decompiler = new DecompInterface();
        try {
            if (completed && !decompiler.openProgram(currentProgram)) {
                throw new IllegalStateException(decompiler.getLastMessage());
            }
            int selected = 0;
            for (Function function : functions) {
                monitor.checkCancelled();
                String entry = addr(function.getEntryPoint());
                boolean wanted = all || requested.contains(entry);
                Map<String, Object> row;
                if (!completed || !wanted || (limit >= 0 && selected >= limit)) {
                    row = map("address", entry, "name", function.getName(), "requested", wanted,
                        "status", "skipped", "reason", !completed ? "automatic analysis timed out"
                            : !wanted ? "outside requested entries" : "explicit max_functions limit");
                } else {
                    selected++;
                    try {
                        row = observe(decompiler, function, output, timeout);
                    } catch (Exception error) {
                        row = map("address", entry, "name", function.getName(), "requested", true,
                            "status", "failed", "reason", error.toString());
                    }
                }
                writeJson(output.resolve("functions").resolve(entry.substring(2) + ".json"), row);
            }
            writeJson(output.resolve("adapter.json"), map("status", completed ? "ok" : "timeout",
                "reason", completed ? null : "automatic analysis timed out",
                "version", Application.getApplicationVersion(), "language", currentProgram.getLanguageID().toString(),
                "compiler_spec", currentProgram.getCompilerSpec().getCompilerSpecID().toString(),
                "reference_entries_used_for_discovery", false));
        } finally {
            decompiler.dispose();
        }
    }
}
