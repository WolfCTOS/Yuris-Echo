using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace LuaApiLauncher;

/// <summary>
/// Reads the scenario out of a CnCNet map package (.mmx for Red Alert 2,
/// .yro for Yuri's Revenge). Those files are Westwood MIX archives whose
/// payload is a plain-text .map - the spawner cannot read the archive, so we
/// pull the INI body out and hand it to <see cref="IniFile"/> as bytes.
///
/// We deliberately avoid decrypting the MIX index: the data section itself is
/// never encrypted, and a downloaded map package always contains exactly one
/// scenario. The first INI section header followed by a run of text bytes is
/// therefore unambiguous, and the optional 20-byte SHA-1 trailer tells us
/// where the payload ends.
/// </summary>
public static class PackedMapReader
{
    private const uint ChecksumFlag = 0x00010000;

    private sealed class CacheEntry
    {
        public long Ticks;
        public long Size;
        public byte[]? Bytes;
    }

    private static readonly object _gate = new();
    private static readonly Dictionary<string, CacheEntry> _cache =
        new(StringComparer.OrdinalIgnoreCase);

    public static bool IsPacked(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        var ext = Path.GetExtension(path);
        return ext.Equals(".mmx", StringComparison.OrdinalIgnoreCase)
            || ext.Equals(".yro", StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>True when the archive really holds a readable scenario.</summary>
    public static bool CanReadMap(string path) => TryReadMap(path, out _);

    public static bool TryReadMap(string path, out byte[] mapBytes)
    {
        mapBytes = Array.Empty<byte>();
        try
        {
            var fi = new FileInfo(path);
            if (!fi.Exists) return false;

            lock (_gate)
            {
                if (_cache.TryGetValue(fi.FullName, out var cached)
                    && cached.Ticks == fi.LastWriteTimeUtc.Ticks
                    && cached.Size == fi.Length)
                {
                    if (cached.Bytes == null) return false;
                    mapBytes = cached.Bytes;
                    return true;
                }
            }

            var data = File.ReadAllBytes(path);
            var ok = TryExtract(data, out var bytes);
            lock (_gate)
            {
                _cache[fi.FullName] = new CacheEntry
                {
                    Ticks = fi.LastWriteTimeUtc.Ticks,
                    Size = fi.Length,
                    Bytes = ok ? bytes : null
                };
            }
            if (!ok) return false;
            mapBytes = bytes;
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static bool TryExtract(byte[] data, out byte[] mapBytes)
    {
        mapBytes = Array.Empty<byte>();
        if (data.Length < 16) return false;

        var flags = BitConverter.ToUInt32(data, 0);
        var end = data.Length;
        if ((flags & ChecksumFlag) != 0 && end >= 20) end -= 20;

        // The first section of the payload is not guaranteed to be preceded by
        // a newline (it follows the encrypted MIX index), so try every plausible
        // header and keep the first one that looks like a scenario.
        foreach (var start in FindSections(data, end))
        {
            var stop = end;
            // A malformed archive could carry binary bytes between the INI and
            // the checksum; cut at the first byte that cannot appear in a scenario.
            for (var i = start; i < stop; i++)
            {
                var b = data[i];
                if (b == 0 || b == 0x7F || (b < 0x20 && b != 9 && b != 10 && b != 13))
                {
                    stop = i;
                    break;
                }
            }
            while (stop > start && data[stop - 1] is 9 or 10 or 13 or 32) stop--;
            if (stop - start < 64) continue;

            var slice = new byte[stop - start];
            Array.Copy(data, start, slice, 0, slice.Length);

            // Latin-1 keeps every byte round-trippable, which is all we need
            // for these ASCII markers (byte offsets stay unchanged).
            var text = Encoding.Latin1.GetString(slice);
            if (text.IndexOf("[Map]", StringComparison.OrdinalIgnoreCase) < 0
                || text.IndexOf("[Waypoints]", StringComparison.OrdinalIgnoreCase) < 0
                || text.IndexOf("Theater=", StringComparison.OrdinalIgnoreCase) < 0)
                continue;

            mapBytes = slice;
            return true;
        }
        return false;
    }

    private static IEnumerable<int> FindSections(byte[] data, int end)
    {
        for (var i = 4; i < end - 2; i++)
        {
            if (data[i] != (byte)'[') continue;

            var j = i + 1;
            while (j < end && IsSectionNameByte(data[j])) j++;
            if (j == i + 1 || j >= end || data[j] != (byte)']') continue;

            var k = j + 1;
            while (k < end && data[k] is (byte)' ' or (byte)'\t') k++;
            if (k < end && data[k] != (byte)'\n' && data[k] != (byte)'\r') continue;
            yield return i;
        }
    }

    private static bool IsSectionNameByte(byte b) =>
        b is >= (byte)'A' and <= (byte)'Z'
        or >= (byte)'a' and <= (byte)'z'
        or >= (byte)'0' and <= (byte)'9'
        or (byte)'_' or (byte)'-' or (byte)'.' or (byte)' ';
}
