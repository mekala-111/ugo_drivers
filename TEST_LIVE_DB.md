# Test / Live database switch

The app selects an API URL at build time; the backend then selects its database. Do not put MySQL credentials in the app.

- Live: `https://ugo-api.icacorp.org` → Live DB.
- Test (current default for new builds): `https://ugo-api.icacorp.org/test-api` → `ugo_taxi_test`.

From this project directory:

```sh
flutter build apk --dart-define=APP_ENV=test
flutter build appbundle --dart-define=APP_ENV=live
```

Always pass `APP_ENV=live` for a Play Store release. `API_BASE_URL` can override either URL for a custom build. Existing Play Store installs keep their compiled Live URL. The central setting is `lib/config.dart`; the Test socket path is selected there too.

Debug APKs install as **UGO Driver Test** (`com.ugotaxi_rajkumar.driver.test`) beside the Play Store app, preserving its data. The debug Google services file currently reuses the existing Firebase app settings with the test package name. Register that package and the debug signing certificate in Firebase before relying on phone OTP in this separate app. A debug APK cannot update the Play Store signed package because Android requires the same signing key.
