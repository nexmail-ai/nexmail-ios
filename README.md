# nexmail push for iOS

App push through nexmail. iOS 15 and later, Xcode 16 and later, no dependencies.

Not released yet: the package is not published, and push is not open to every
nexmail account.

## Set up

1. In nexmail, open the brand's Sending settings, add your app under App push,
   and upload your Apple push key. Copy the app key (`nxa_...`).
2. In Xcode, add the package `https://github.com/nexmail-ai/nexmail-ios` and link
   `NexmailPush` to your app.
3. Under Signing & Capabilities, add Push Notifications.
4. Start it in your app delegate:

```swift
import NexmailPush

func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
) -> Bool {
    Nexmail.initialize(appKey: "nxa_...")
    Nexmail.onOpened { notification in
        // Go to notification.url, or use notification.data.
    }
    return true
}

func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    Nexmail.didRegister(deviceToken: deviceToken)
}

func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    Nexmail.didFailToRegister(error: error)
}
```

A SwiftUI app needs an app delegate for this:
`@UIApplicationDelegateAdaptor(AppDelegate.self) var delegate`.

Then ask for permission where it makes sense in your app:

```swift
await Nexmail.requestPermission()
```

## People

```swift
Nexmail.login(userId: user.id, signature: signature)  // after sign-in, and at each start
Nexmail.logout()                                      // at sign-out
```

`signature` proves that this person really is that user. The app key is public, so
without one, anyone could log in with someone else's user ID and get their pushes.
Your server makes it when the person signs in and returns it with your own sign-in
response: the hex HMAC-SHA256 of the user ID, with the app's signing secret. Never
make it in the app.

On your server:

```js
// Node.js
const signature = crypto
  .createHmac('sha256', process.env.NEXMAIL_PUSH_SIGNING_SECRET)
  .update(userId) // or `${userId}\n${email}` when the app passes the email
  .digest('hex');
```

```python
# Python
signature = hmac.new(secret.encode(), user_id.encode(), hashlib.sha256).hexdigest()
```

Both work offline: the latest one is sent when the phone is back.

If nexmail should know their email, pass it too. The signature must then be of the
user ID, a newline and the email:

```swift
Nexmail.login(userId: user.id, signature: signature, email: user.email)
```

## What they do

```swift
Nexmail.identify(firstName: "Ana", lastName: "Silva", properties: ["plan": "pro"])
Nexmail.track("Workout Finished", properties: ["minutes": 32])
```

`login` says who the person is; `identify` adds what you know about them, so it takes
no user ID. Properties merge into what is
there, `NSNull()` removes one, and only a change is sent, so you can call it at each
start. `track` records an event, which can start a flow.

Both are kept on the phone until they are sent, for up to 7 days and 500 events.
What is done before anyone signs in goes to whoever signs in next. Anything an app
says can be faked by someone determined, so send orders from your server; nexmail
refuses them from an app.

## Set up with a coding agent

Paste this into your agent, with your app key:

```text
Add nexmail push to this app. Read the README of nexmail-ios (github.com/nexmail-ai/nexmail-ios) first and follow it.
My app key is nxa_...

- Add the Swift package, and the Push Notifications capability.
- Start it in the app delegate and pass on the two push token callbacks.
- On the server, return a push signature with the sign-in response: the hex
  HMAC-SHA256 of the user ID, with the secret in NEXMAIL_PUSH_SIGNING_SECRET.
  Never put that secret, or an API key (nxm_...), in the app.
- Call login after sign-in and at each start while signed in, and logout at
  sign-out.
- In onOpened, send the push's url through this app's own navigation.
- Ask for permission at a moment that makes sense, not at first launch.
- Print onError, and tell me what I still have to do by hand.
```

## Images

Add a Notification Service Extension target, link `NexmailNotificationService`
to it, and replace its class:

```swift
import NexmailNotificationService

final class NotificationService: NexmailServiceExtension {}
```

## When something is wrong

```swift
Nexmail.onError = { error in print(error) }
```

It reports what you can fix: a wrong app key, a bad signature, a missing
capability. The SDK logs the same, and never logs a token, a user ID or a push's
content.

If your app sets its own `UNUserNotificationCenter` delegate, set it before
`initialize` and it keeps getting every push that is not from nexmail.

## Privacy

The package has a privacy manifest. It sends your user ID, an ID made for this
install, the push token, the permission, the app and iOS version, the phone's
model, its language and time zone, which pushes were tapped, and whatever you
pass to `login`, `identify` and `track`. There is no tracking across apps.
