import AppIntents
import ExtensionFoundation   // the extension's @main entry point

/// Dew Mail's Focus filter, for iOS to run when a Focus comes on or goes off while Dew Mail is closed: it gives
/// iOS the filter's accounts, so new-mail alerts from the others stay quiet (the app alone would only hear of the
/// Focus once it's opened). The filter itself is AccountsFocusFilter, shared with the app.
@main
struct DewMailIntents: AppIntentsExtension {}
