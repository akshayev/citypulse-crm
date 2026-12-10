/**
 * Turn Supabase auth errors into user-facing text.
 *
 * supabase-js reports an unreachable server (paused/deleted project, DNS
 * failure, offline) as AuthRetryableFetchError with the bare message
 * "Failed to fetch". That tells the user nothing, so map it to a clear message.
 */
export const AUTH_UNREACHABLE_MESSAGE =
  "Can't reach the authentication server. Check your internet connection and try again in a moment. If this keeps happening, the service may be temporarily down.";

export const DEACTIVATED_MESSAGE =
  "This account has been deactivated. Ask your admin if you need access again.";

type MaybeAuthError = { name?: string; message?: string; status?: number } | null | undefined;

export function isNetworkError(error: MaybeAuthError | unknown): boolean {
  const e = error as MaybeAuthError;
  if (!e) return false;
  return (
    e.name === "AuthRetryableFetchError" ||
    e.status === 0 ||
    /failed to fetch|fetch failed|networkerror|network request failed|load failed/i.test(
      e.message ?? ""
    )
  );
}

export function authErrorMessage(error: MaybeAuthError | unknown): string {
  if (isNetworkError(error)) {
    console.error("Supabase auth request failed (network):", error);
    return AUTH_UNREACHABLE_MESSAGE;
  }
  const message = (error as MaybeAuthError)?.message ?? "";
  if (/banned/i.test(message)) return DEACTIVATED_MESSAGE;
  return message || "Something went wrong. Please try again.";
}
