#:property PublishAot=false
// .NET 10 file-based application. Read metadata only, never load the assembly.
// Output is a sequence of records keyed by fully-qualified IL2CPP type name.
using System.Reflection;
using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;
using System.Text.Json;

if (args.Length != 2) throw new ArgumentException("Usage: ReadIl2Cpp.cs Cpp2IL.dll out.jsonl");
using var pe = new PEReader(File.OpenRead(args[0]));
var reader = pe.GetMetadataReader();
var names = new TypeNames();
using var output = new StreamWriter(args[1]);
foreach (var handle in reader.TypeDefinitions)
{
    var type = reader.GetTypeDefinition(handle);
    var name = names.GetTypeFromDefinition(reader, handle, 0);
    var parent = names.Resolve(reader, type.BaseType);
    var fields = new List<object>();
    var methods = new List<object>();
    foreach (var fieldHandle in type.GetFields())
    {
        var f = reader.GetFieldDefinition(fieldHandle);
        if ((f.Attributes & FieldAttributes.Static) != 0) continue;
        var attr = Attributes(f.GetCustomAttributes());
        if (attr.TryGetValue("Offset", out var offset) || parent == "System.Enum")
            fields.Add(new { name = reader.GetString(f.Name), type = f.DecodeSignature(names, 0), offset });
    }
    foreach (var methodHandle in type.GetMethods())
    {
        var m = reader.GetMethodDefinition(methodHandle);
        var attr = Attributes(m.GetCustomAttributes());
        if (!attr.TryGetValue("RVA", out var rva)) continue;
        var signature = m.DecodeSignature(names, 0);
        var paramNames = new string[signature.ParameterTypes.Length];
        foreach (var p in m.GetParameters().Select(reader.GetParameter))
            if (p.SequenceNumber > 0) paramNames[p.SequenceNumber - 1] = reader.GetString(p.Name);
        methods.Add(new {
            name = reader.GetString(m.Name), token = attr["Token"], rva,
            offset = attr["Offset"], size = attr["Length"],
            instance = signature.Header.IsInstance, result = signature.ReturnType,
            types = signature.ParameterTypes, parameters = paramNames,
        });
    }
    output.WriteLine(JsonSerializer.Serialize(new { name, parent, fields, methods }));
}

// Cpp2IL stores addresses and original metadata tokens as named string fields.
// Follow CustomAttribute handles because the blob heap deduplicates shared bodies.
Dictionary<string, int> Attributes(CustomAttributeHandleCollection handles)
{
    var result = new Dictionary<string, int>();
    foreach (var handle in handles)
    {
        var attr = reader.GetCustomAttribute(handle);
        var target = attr.Constructor.Kind switch {
            HandleKind.MethodDefinition => (EntityHandle)reader.GetMethodDefinition(
                (MethodDefinitionHandle)attr.Constructor).GetDeclaringType(),
            HandleKind.MemberReference => reader.GetMemberReference((MemberReferenceHandle)attr.Constructor).Parent,
            _ => default
        };
        if (names.Resolve(reader, target) is not ("Cpp2ILInjected.AddressAttribute" or
            "Cpp2ILInjected.TokenAttribute" or "Cpp2ILInjected.FieldOffsetAttribute")) continue;
        var blob = reader.GetBlobReader(attr.Value);
        if (blob.ReadUInt16() != 1) throw new InvalidDataException("Unexpected attribute encoding");
        int count = blob.ReadUInt16();
        for (int i = 0; i < count; i++)
        {
            if (blob.ReadByte() != 0x53 || blob.ReadByte() != 0x0e)
                throw new InvalidDataException("Expected string field");
            var key = blob.ReadSerializedString()!;
            result.Add(key, Convert.ToInt32(blob.ReadSerializedString(), 16));
        }
    }
    return result;
}

sealed class TypeNames : ISignatureTypeProvider<string, int>
{
    public string Resolve(MetadataReader r, EntityHandle handle) => handle.IsNil ? "" : handle.Kind switch {
        HandleKind.TypeDefinition => GetTypeFromDefinition(r, (TypeDefinitionHandle)handle, 0),
        HandleKind.TypeReference => GetTypeFromReference(r, (TypeReferenceHandle)handle, 0),
        HandleKind.TypeSpecification => GetTypeFromSpecification(r, 0, (TypeSpecificationHandle)handle, 0),
        _ => ""
    };

    public string GetTypeFromDefinition(MetadataReader r, TypeDefinitionHandle h, byte kind)
    {
        var t = r.GetTypeDefinition(h);
        return (t.IsNested ? Resolve(r, t.GetDeclaringType()) + "+" : r.GetString(t.Namespace) + ".")
            + r.GetString(t.Name);
    }
    public string GetTypeFromReference(MetadataReader r, TypeReferenceHandle h, byte kind)
    {
        var t = r.GetTypeReference(h);
        return r.GetString(t.Namespace) + "." + r.GetString(t.Name);
    }
    public string GetTypeFromSpecification(MetadataReader r, int context, TypeSpecificationHandle h, byte kind)
        => r.GetTypeSpecification(h).DecodeSignature(this, context);
    public string GetPrimitiveType(PrimitiveTypeCode code) => "System." + code;
    public string GetGenericInstantiation(string type, System.Collections.Immutable.ImmutableArray<string> args) => type;
    public string GetSZArrayType(string type) => type + "[]";
    public string GetArrayType(string type, ArrayShape shape) => type + "[]";
    public string GetPointerType(string type) => type + "*";
    public string GetByReferenceType(string type) => type + "*";
    public string GetFunctionPointerType(MethodSignature<string> signature) => "System.IntPtr";
    public string GetGenericMethodParameter(int context, int index) => "!!" + index;
    public string GetGenericTypeParameter(int context, int index) => "!" + index;
    public string GetModifiedType(string modifier, string unmodified, bool required) => unmodified;
    public string GetPinnedType(string type) => type;
}
