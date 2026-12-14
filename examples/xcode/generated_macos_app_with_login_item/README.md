# macOS app with a login item

The project contains a macOS app that embeds a login item in `Contents/Library/LoginItems`.
The login item links two dynamic frameworks: one that the app also links, and one that only the login item links.
The app embeds both frameworks in its own `Contents/Frameworks`, and the login item loads them from there, so the login item bundle has no `Frameworks` folder.
