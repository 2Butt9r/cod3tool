namespace Cod3ToolAgent.App;

/// <summary>
/// Protocol version exchanged during pairing/connection (DECISIONS.md §18).
/// Integer, starts at 1. When the peer's version is outside the supported
/// range the clients refuse to connect and show a plain-Chinese message
/// ("手機端太舊，請更新 App" / "電腦端太舊，請更新電腦端") instead of a
/// generic connection failure.
/// </summary>
public static class ProtocolVersion
{
    /// <summary>This agent's protocol version.</summary>
    public const int Current = 1;

    /// <summary>Oldest phone protocol version this agent can still talk to.</summary>
    public const int MinimumSupported = 1;

    /// <summary>True when the phone's protocol version is compatible with this agent.</summary>
    public static bool IsCompatible(int phoneVersion) =>
        phoneVersion >= MinimumSupported && phoneVersion <= Current;

    /// <summary>
    /// Chinese message when the phone's version is incompatible; null when compatible.
    /// 0 means the phone is too old to send a version at all.
    /// </summary>
    public static string? IncompatibilityMessage(int phoneVersion)
    {
        if (phoneVersion < MinimumSupported)
            return "手機端太舊，請更新 App";
        if (phoneVersion > Current)
            return "電腦端太舊，請更新電腦端";
        return null;
    }
}
