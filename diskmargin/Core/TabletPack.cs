using System.Buffers.Binary;
using System.Runtime.Versioning;
using System.Security.Cryptography;

namespace DiskMargin;

[SupportedOSPlatform("windows")]
internal static class TabletPack
{
    // New layout: magic/version, wrapped key size (LE), DPAPI key, nonce, tag, ciphertext.
    static ReadOnlySpan<byte> Magic => "DMPACK03"u8;
    const int KeySize = 32, NonceSize = 12, TagSize = 16;
    const DataProtectionScope Scope = DataProtectionScope.CurrentUser;

    internal static byte[] Seal(ReadOnlySpan<byte> content)
    {
        var key = RandomNumberGenerator.GetBytes(KeySize);
        try
        {
            var wrapped = ProtectedData.Protect(key, null, Scope);
            int headerSize = Magic.Length + sizeof(int) + wrapped.Length + NonceSize;
            var data = new byte[checked(headerSize + TagSize + content.Length)];
            var header = data.AsSpan(0, headerSize);
            Magic.CopyTo(header);
            BinaryPrimitives.WriteInt32LittleEndian(header[Magic.Length..], wrapped.Length);
            wrapped.CopyTo(header[(Magic.Length + sizeof(int))..]);
            var nonce = header[^NonceSize..];
            RandomNumberGenerator.Fill(nonce);
            using var cipher = new AesGcm(key, TagSize);
            cipher.Encrypt(nonce, content, data.AsSpan(headerSize + TagSize),
                data.AsSpan(headerSize, TagSize), header);
            return data;
        }
        finally { CryptographicOperations.ZeroMemory(key); }
    }

    internal static byte[] Open(byte[] data)
    {
        if (!data.AsSpan().StartsWith(Magic))
            return ProtectedData.Unprotect(data, null, Scope);

        int prefix = Magic.Length + sizeof(int);
        if (data.Length < prefix + NonceSize + TagSize)
            throw new InvalidDataException("Cabeçalho incompleto.");
        int size = BinaryPrimitives.ReadInt32LittleEndian(data.AsSpan(Magic.Length));
        if (size <= 0 || size > data.Length - prefix - NonceSize - TagSize)
            throw new InvalidDataException("Tamanho de chave inválido.");

        int headerSize = prefix + size + NonceSize;
        var header = data.AsSpan(0, headerSize);
        var key = ProtectedData.Unprotect(header.Slice(prefix, size).ToArray(), null, Scope);
        try
        {
            if (key.Length != KeySize) throw new InvalidDataException("Chave de lote inválida.");
            var payload = data.AsSpan(headerSize + TagSize);
            var plain = new byte[payload.Length];
            using var cipher = new AesGcm(key, TagSize);
            cipher.Decrypt(header[^NonceSize..], payload, data.AsSpan(headerSize, TagSize), plain, header);
            return plain;
        }
        finally { CryptographicOperations.ZeroMemory(key); }
    }
}
