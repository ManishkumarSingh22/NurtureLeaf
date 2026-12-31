// =============================================================================
// NurtureLeaf — Phase 1B: Shared Supabase Auth Client Configuration
//
// IMPORTANT:
//   - Configure ONLY your public Supabase Project URL and public publishable /
//     anon key below.
//   - NEVER place a service_role key, sb_secret_* key, database password, or
//     private provider secret in this file or any frontend file.
//   - GitHub Pages serves this file publicly; real access control is enforced
//     by Supabase Auth JWT verification and PostgreSQL Row Level Security (RLS).
// =============================================================================

(function (global) {
  "use strict";

  // Replace these placeholders locally with your Supabase project values:
  // Dashboard -> Settings -> API
  const SUPABASE_URL = "https://nclyyiwepefvfvcgmadc.supabase.co";
  const SUPABASE_PUBLISHABLE_KEY = "sb_publishable_Cs612StWeYv0hdvtziriGQ_S5DNSWCU";

  // Configurable Email OTP code length (Supabase default is 6; update to 8 if
  // configured differently in Authentication -> Sign In / Providers -> Email).
  const SUPABASE_OTP_LENGTH = 8;

  // Non-sensitive sessionStorage key storing { email, mode } between signup/login
  // and otp.html. NEVER used as proof of authentication.
  const PENDING_OTP_KEY = "nurtureLeafPendingOtp";

  const MIN_PASSWORD_LENGTH = 8;

  let cachedClient = null;

  function isPlaceholder(value) {
    if (typeof value !== "string") return true;
    const trimmed = value.trim();
    return (
      trimmed === "" ||
      trimmed.includes("YOUR_SUPABASE") ||
      trimmed.includes("REPLACE_WITH")
    );
  }

  function isValidSupabaseUrl(url) {
    if (isPlaceholder(url)) return false;
    try {
      const parsed = new URL(url.trim());
      if (parsed.protocol === "https:") return true;
      return (
        parsed.protocol === "http:" &&
        (parsed.hostname === "localhost" || parsed.hostname === "127.0.0.1")
      );
    } catch (e) {
      return false;
    }
  }

  function getOtpLength() {
    const parsed = Number.parseInt(String(SUPABASE_OTP_LENGTH), 10);
    if (Number.isInteger(parsed) && parsed >= 4 && parsed <= 10) {
      return parsed;
    }
    return 6;
  }

  function hasSdk() {
    return Boolean(global.supabase && typeof global.supabase.createClient === "function");
  }

  function isConfigured() {
    return (
      isValidSupabaseUrl(SUPABASE_URL) &&
      !isPlaceholder(SUPABASE_PUBLISHABLE_KEY) &&
      hasSdk()
    );
  }

  function getConfigurationErrorMessage() {
    if (!hasSdk()) {
      return "Authentication service failed to load. Please check your connection and refresh the page.";
    }
    return "Supabase is not configured yet. Add your SUPABASE_URL and public publishable/anon key in supabase-config.js.";
  }

  function getClient() {
    if (!isConfigured()) return null;
    if (!cachedClient) {
      cachedClient = global.supabase.createClient(
        SUPABASE_URL.trim(),
        SUPABASE_PUBLISHABLE_KEY.trim(),
        {
          auth: {
            flowType: "pkce",
            persistSession: true,
            autoRefreshToken: true,
            detectSessionInUrl: true
          }
        }
      );
    }
    return cachedClient;
  }

  // Builds absolute URLs relative to the current directory so redirects work
  // both locally and under the GitHub Pages /NurtureLeaf/ subpath.
  function getAppUrl(page) {
    const safePage = String(page || "index.html").replace(/^\/+/, "");
    return new URL(safePage, global.location.href).href;
  }

  function hasAuthCallbackParams() {
    const search = global.location.search || "";
    const hash = global.location.hash || "";
    return (
      /[?&](code|error|error_code|error_description|token_hash|type)=/i.test(search) ||
      /(access_token|refresh_token|error|error_description|type=recovery)=?/i.test(hash)
    );
  }

  function getAuthErrorFromUrl() {
    const params = new URLSearchParams(global.location.search || "");
    const hashParams = new URLSearchParams((global.location.hash || "").replace(/^#/, ""));
    const description = params.get("error_description") || hashParams.get("error_description");
    const error = params.get("error") || hashParams.get("error");
    if (!description && !error) return null;
    return description || "The authentication link is invalid or has expired.";
  }

  function isRecoveryUrlHint() {
    const params = new URLSearchParams(global.location.search || "");
    const hashParams = new URLSearchParams((global.location.hash || "").replace(/^#/, ""));
    return params.get("type") === "recovery" || hashParams.get("type") === "recovery";
  }

  function clearAuthUrlParams() {
    if (!global.history || typeof global.history.replaceState !== "function") return;
    try {
      const url = new URL(global.location.href);
      const keysToRemove = [
        "code",
        "error",
        "error_code",
        "error_description",
        "token_hash",
        "type",
        "reason"
      ];
      let changed = false;
      keysToRemove.forEach((key) => {
        if (url.searchParams.has(key)) {
          url.searchParams.delete(key);
          changed = true;
        }
      });
      if (url.hash && /(access_token|refresh_token|error|type=recovery)/i.test(url.hash)) {
        url.hash = "";
        changed = true;
      }
      if (changed) {
        const cleanPath = url.pathname + (url.search ? url.search : "") + (url.hash ? url.hash : "");
        global.history.replaceState({}, document.title, cleanPath);
      }
    } catch (e) {
      // Ignore history API issues gracefully
    }
  }

  // Waits briefly for Supabase's PKCE URL code exchange to complete so auth
  // guards do not race ahead of ?code=... handling.
  function waitForAuthCallbackSettlement(client, timeoutMs) {
    if (!client || !hasAuthCallbackParams()) {
      return Promise.resolve({ event: null, session: null });
    }
    const maxWait = typeof timeoutMs === "number" ? timeoutMs : 4000;
    return new Promise((resolve) => {
      let settled = false;
      let subscription = null;

      const finish = (result) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        if (subscription && typeof subscription.unsubscribe === "function") {
          subscription.unsubscribe();
        }
        resolve(result);
      };

      const timer = setTimeout(() => finish({ event: "TIMEOUT", session: null }), maxWait);

      try {
        const res = client.auth.onAuthStateChange((event, session) => {
          if (
            event === "SIGNED_IN" ||
            event === "PASSWORD_RECOVERY" ||
            event === "INITIAL_SESSION" ||
            event === "TOKEN_REFRESHED"
          ) {
            // Only settle immediately on INITIAL_SESSION if we actually have a session
            // or if the URL contains an explicit error.
            if (event === "INITIAL_SESSION" && !session && !getAuthErrorFromUrl()) {
              return;
            }
            finish({ event, session });
          }
        });
        subscription = res && res.data ? res.data.subscription : null;
      } catch (e) {
        finish({ event: "ERROR", session: null });
      }
    });
  }

  // Server-verified JWT check. Never trusts cached localStorage flags alone.
  async function getVerifiedUser() {
    const client = getClient();
    if (!client) {
      return {
        user: null,
        configured: false,
        error: new Error(getConfigurationErrorMessage())
      };
    }
    try {
      const { data, error } = await client.auth.getUser();
      if (error || !data || !data.user) {
        return { user: null, configured: true, error: error || null };
      }
      return { user: data.user, configured: true, error: null };
    } catch (e) {
      return { user: null, configured: true, error: e };
    }
  }

  function setPendingOtp(email, mode) {
    try {
      const payload = {
        email: String(email || "").trim().toLowerCase(),
        mode: mode === "email" ? "email" : "signup"
      };
      global.sessionStorage.setItem(PENDING_OTP_KEY, JSON.stringify(payload));
    } catch (e) {
      // Ignore storage errors gracefully
    }
  }

  function getPendingOtp() {
    try {
      const raw = global.sessionStorage.getItem(PENDING_OTP_KEY);
      if (!raw) return null;
      const parsed = JSON.parse(raw);
      if (!parsed || typeof parsed.email !== "string") return null;
      return {
        email: parsed.email.trim().toLowerCase(),
        mode: parsed.mode === "email" ? "email" : "signup"
      };
    } catch (e) {
      return null;
    }
  }

  function clearPendingOtp() {
    try {
      global.sessionStorage.removeItem(PENDING_OTP_KEY);
    } catch (e) {
      // Ignore storage errors gracefully
    }
  }

  // Signs out via Supabase Auth. Does NOT clear localStorage["myPlants"].
  async function signOutUser() {
    clearPendingOtp();
    const client = getClient();
    if (!client) {
      return { error: null };
    }
    try {
      const { error } = await client.auth.signOut();
      return { error: error || null };
    } catch (e) {
      return { error: e };
    }
  }

  function validatePassword(password) {
    return typeof password === "string" && password.length >= MIN_PASSWORD_LENGTH;
  }

  function mapAuthError(error, context) {
    const raw = String((error && error.message) || "").toLowerCase();

    if (raw.includes("invalid login credentials") || raw.includes("invalid credentials")) {
      return "Invalid email or password.";
    }
    if (raw.includes("email not confirmed")) {
      return "Please confirm your email address before signing in.";
    }
    if (raw.includes("rate limit") || raw.includes("too many requests") || raw.includes("security purposes")) {
      return "Too many attempts. Please wait a moment and try again.";
    }
    if (raw.includes("token has expired") || raw.includes("otp expired") || raw.includes("invalid") && context === "otp") {
      return "Invalid or expired verification code. Please check the code or request a new one.";
    }
    if (raw.includes("weak password") || raw.includes("password should be at least")) {
      return `Password must be at least ${MIN_PASSWORD_LENGTH} characters long.`;
    }
    if (raw.includes("same password") || raw.includes("different from the old password")) {
      return "Please choose a new password different from your current password.";
    }
    if (raw.includes("fetch") || raw.includes("network")) {
      return "Network error. Please check your internet connection and try again.";
    }
    if (context === "login") {
      return "Unable to sign in. Please verify your email and password and try again.";
    }
    if (context === "signup") {
      return "Unable to create your account right now. Please try again.";
    }
    if (context === "otp") {
      return "Verification failed. Please check the code and try again.";
    }
    if (context === "resend") {
      return "Could not resend the verification email right now. Please try again later.";
    }
    if (context === "reset") {
      return "Could not update your password. Your reset link may have expired.";
    }
    return "An unexpected authentication error occurred. Please try again.";
  }

  global.NurtureLeafAuth = Object.freeze({
    SUPABASE_URL,
    SUPABASE_PUBLISHABLE_KEY,
    OTP_LENGTH: getOtpLength(),
    MIN_PASSWORD_LENGTH,
    isConfigured,
    getConfigurationErrorMessage,
    getClient,
    getAppUrl,
    hasAuthCallbackParams,
    getAuthErrorFromUrl,
    isRecoveryUrlHint,
    clearAuthUrlParams,
    waitForAuthCallbackSettlement,
    getVerifiedUser,
    setPendingOtp,
    getPendingOtp,
    clearPendingOtp,
    signOutUser,
    validatePassword,
    mapAuthError
  });
})(window);
