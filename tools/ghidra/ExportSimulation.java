// Batch decompile user-selected simulation functions in a disposable program view.
//@category Popcount
import java.io.*;
import java.nio.file.*;
import java.util.*;

import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.app.decompiler.*;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.*;
import ghidra.program.model.data.*;
import ghidra.program.model.listing.*;
import ghidra.program.model.lang.Register;
import ghidra.program.model.scalar.Scalar;
import ghidra.program.model.symbol.SourceType;

public class ExportSimulation extends GhidraScript {
    private final Map<String, String[]> fields = new LinkedHashMap<>();
    private final Map<String, Structure> structs = new HashMap<>();
    private final Map<Long, String[]> methods = new LinkedHashMap<>();
    private final Set<Long> named = new HashSet<>();
    private DataTypeManager dtm;
    private FunctionManager fm;
    private Address base;

    private DataType type(String name) {
        if (name.endsWith("*")) return dtm.getPointer(type(name.substring(0, name.length() - 1)));
        return switch (name) {
            case "bool" -> BooleanDataType.dataType;
            case "i8" -> SignedByteDataType.dataType;
            case "u8" -> ByteDataType.dataType;
            case "i16" -> ShortDataType.dataType;
            case "u16" -> UnsignedShortDataType.dataType;
            case "i32" -> IntegerDataType.dataType;
            case "u32" -> UnsignedIntegerDataType.dataType;
            case "i64" -> LongLongDataType.dataType;
            case "u64" -> UnsignedLongLongDataType.dataType;
            case "f32" -> FloatDataType.dataType;
            case "f64" -> DoubleDataType.dataType;
            case "void" -> VoidDataType.dataType;
            default -> layout(name);
        };
    }

    private Structure layout(String name) {
        if (structs.containsKey(name)) return structs.get(name);
        String[] row = fields.get(name);
        if (row == null) throw new IllegalArgumentException("Missing type " + name);
        // Resolve the empty structure first so recursive references share a stable type.
        int initial = row[1].equals("1") ? 0 : 16;
        Structure s = (Structure)dtm.addDataType(
            new StructureDataType(new CategoryPath("/Popcount"), name, initial, dtm),
            DataTypeConflictHandler.KEEP_HANDLER);
        structs.put(name, s);
        int used = 0;
        for (int i = 2; i < row.length; i += 3) {
            int offset = Integer.parseInt(row[i]);
            if (offset < used) continue;
            DataType dt = type(row[i + 1]);
            int end = offset + dt.getLength();
            // Never let an inferred pointer eat a following known field.
            if (i + 3 < row.length && end > Integer.parseInt(row[i + 3])) continue;
            if (end > s.getLength() || s.isZeroLength()) {
                s.growStructure(end - (s.isZeroLength() ? 0 : s.getLength()));
            }
            s.replaceAtOffset(offset, dt, dt.getLength(), row[i + 2], null);
            used = end;
        }
        return s;
    }

    private Function ensure(long rva) throws Exception {
        String[] row = methods.get(rva);
        if (row == null) return null;
        Address at = base.add(rva);
        Function f = fm.getFunctionAt(at);
        if (named.contains(rva)) return f;
        if (f == null) {
            f = fm.createFunction(row[2], at, new AddressSet(at), SourceType.IMPORTED);
        } else {
            f.setName(row[2], SourceType.IMPORTED);
        }
        named.add(rva);
        if (row.length > 4) {
            List<Parameter> args = new ArrayList<>();
            for (int i = 5; i < row.length; i += 2) {
                args.add(new ParameterImpl(row[i + 1], type(row[i]), currentProgram));
            }
            f.updateFunction("__fastcall", new ReturnParameterImpl(type(row[4]), currentProgram), args,
                Function.FunctionUpdateType.DYNAMIC_STORAGE_FORMAL_PARAMS, true, SourceType.IMPORTED);
        }
        if (row[2].startsWith("noreturn_")) f.setNoReturn(true);
        return f;
    }

    // Optimized delegate calls and virtual calls end in JMP register.
    // Only treat these as tail calls when the last write to that register
    // loads a single object-relative pointer from a known dispatch slot.
    private boolean dispatch(Instruction jump, AddressSet body) {
        if (!jump.getFlowType().isComputed() || !jump.getFlowType().isJump()) return false;
        Register target = jump.getRegister(0);
        if (target == null) return false;
        Instruction prev = jump;
        for (int i = 0; i < 11; i++) {
            prev = prev.getPrevious();
            if (prev == null || !body.contains(prev.getAddress()) || !prev.getFlowType().isFallthrough()) return false;
            for (Object result : prev.getResultObjects()) {
                if (!(result instanceof Register reg) || !target.getBaseRegister().equals(reg.getBaseRegister())) continue;
                if (!prev.getMnemonicString().equals("MOV") || !target.equals(prev.getRegister(0))) return false;
                int registers = 0;
                long offset = 0;
                for (Object obj : prev.getOpObjects(1)) {
                    if (obj instanceof Register) registers++;
                    else if (obj instanceof Scalar value) offset = value.getSignedValue();
                }
                return registers == 1 && (offset == 0x18 || offset >= 0x138 && (offset-0x138)%16 == 0);
            }
        }
        return false;
    }

    private Function disassembleMethod(long rva, int size) throws Exception {
        Address entry = base.add(rva);
        AddressSet bound = new AddressSet(entry, entry.add(size - 1));
        DisassembleCommand cmd = new DisassembleCommand(entry, bound, true);
        cmd.enableCodeAnalysis(false);
        cmd.applyTo(currentProgram, monitor);
        if (getInstructionAt(entry) == null) throw new IOException("No instruction at entry");
        Function f = ensure(rva);
        // A shared leaf's recorded size may include padding or the next leaf.
        // Only claim instructions reachable from the actual entry point.
        AddressSet instructions = cmd.getDisassembledAddressSet();
        if (instructions != null && instructions.contains(entry)) bound = instructions.intersect(bound);
        f.setBody(bound);
        for (Instruction ins : currentProgram.getListing().getInstructions(bound, true)) {
            if (!ins.getFlowType().isCall() && !ins.getFlowType().isJump()) continue;
            if (dispatch(ins, bound)) {
                ins.setFlowOverride(FlowOverride.CALL_RETURN);
                continue;
            }
            for (Address dest : ins.getFlows()) {
                if (bound.contains(dest)) continue;
                long other = dest.subtract(base);
                if (ins.getFlowType().isCall() && !methods.containsKey(other) &&
                        currentProgram.getMemory().contains(dest) && fm.getFunctionContaining(dest) == null)
                    fm.createFunction("native_" + Long.toHexString(other), dest, new AddressSet(dest), SourceType.IMPORTED);
                Function target = ensure(other);
                if (target != null && ins.getFlowType().isJump() && !ins.getFlowType().isConditional())
                    ins.setFlowOverride(FlowOverride.CALL_RETURN);
            }
        }
        return f;
    }

    private String export(DecompInterface decompiler, long rva, String[] row, Path output)
            throws Exception {
        Function f = disassembleMethod(rva, Integer.parseInt(row[1]));
        DecompileResults result = decompiler.decompileFunction(f, 120, monitor);
        if (!result.decompileCompleted() || result.getDecompiledFunction() == null)
            throw new IOException("Decompiler: " + result.getErrorMessage());
        String code = result.getDecompiledFunction().getC();
        String header = String.format("// RVA 0x%X, %s\n", rva, row[3]);
        Path path = output.resolve(String.format("%08x.c", rva));
        Files.writeString(path, header + code);
        if (code.contains("halt_baddata") || code.contains("Bad instruction"))
            return "incomplete";
        if (code.contains("WARNING: Possible PIC") || code.contains("WARNING: Could not recover") ||
            code.contains("WARNING: Unimplemented") || code.contains("WARNING: Control flow"))
            return "review";
        return code.contains("WARNING:") ? "warning" : "ok";
    }

    @Override
    public void run() throws Exception {
        String[] args = getScriptArgs();
        Path dir = Path.of(args[0]);
        if (!args[1].equalsIgnoreCase(currentProgram.getExecutableSHA256()))
            throw new IOException("Unexpected executable hash in the project");
        base = currentProgram.getImageBase();
        fm = currentProgram.getFunctionManager();
        dtm = currentProgram.getDataTypeManager();
        for (String line : Files.readAllLines(dir.resolve("fields.tsv"))) {
            String[] parts = line.split("\t");
            fields.put(parts[0], parts);
        }
        try (BufferedReader in = Files.newBufferedReader(dir.resolve("methods.tsv"))) {
            String line;
            while ((line = in.readLine()) != null) {
                String[] row = line.split("\t");
                methods.put(Long.parseLong(row[0]), row);
            }
        }
        Path output = Files.createDirectories(dir.resolve("c"));
        DecompInterface decompiler = new DecompInterface();
        DecompileOptions options = new DecompileOptions();
        options.setRespectReadOnly(true);
        decompiler.setOptions(options);
        decompiler.toggleSyntaxTree(false);
        int count = 0, failures = 0;
        try (PrintWriter log = new PrintWriter(Files.newBufferedWriter(dir.resolve(args[2])))) {
            if (!decompiler.openProgram(currentProgram)) throw new IOException(decompiler.getLastMessage());
            for (var method : methods.entrySet()) {
                String[] row = method.getValue();
                if (row[3].equals("-")) continue;
                monitor.checkCancelled();
                String status;
                try {
                    status = export(decompiler, method.getKey(), row, output);
                } catch (Exception e) {
                    if (++failures <= 3) printerr(e.toString() + " " + Arrays.toString(e.getStackTrace()));
                    status = "failed\t" + e.toString().replace('\n', ' ');
                }
                log.printf("%08x\t%s%n", method.getKey(), status);
                if (++count % 100 == 0) {
                    log.flush();
                    println("Exported " + count + " functions, " + failures + " failed");
                }
            }
        } finally {
            decompiler.dispose();
        }
        println("Processed " + count + " functions, " + failures + " failed");
    }
}
