# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Development Commands

### Setup
- Run `scripts/setup.sh` to initialize the development environment - installs SwiftLint and sets up git hooks
- Install `xcodegen` if not already installed: `brew install xcodegen`
- Pre-commit hooks automatically run `xcodegen`

### Building and Testing
- **Build**: 
  - Xcode: Open `SuperwallKit.xcodeproj` in Xcode (auto-generated from `project.yml`)
  - Command Line: Use `scripts/build.sh` to build the framework via xcodebuild (automatically runs xcodegen)
- **Tests**: 
  - Xcode: Run tests using the `SuperwallKitTests` scheme in Xcode
  - Command Line: Use `scripts/test.sh` to run tests via xcodebuild (automatically runs xcodegen)
- **Linting**: Use `scripts/lint.sh` to run SwiftLint with configuration from `.swiftlint.yml`
- **Project Generation**: Run `xcodegen` to regenerate Xcode project from `project.yml`

### Package Management
- Swift Package Manager is the only way SuperwallKit is distributed, via `Package.swift`. CocoaPods no longer accepts new versions, so there's no podspec; 4.18.3 is the last version published there.
- Dependencies: `superscript-ios-next` at exact version 1.0.18 (slim binary-target distribution; replaces the legacy `Superscript-iOS` repo whose committed xcframework bloated clones)

## Architecture Overview

SuperwallKit is an iOS SDK for remote paywall configuration and A/B testing. The architecture follows a dependency injection pattern centered around `DependencyContainer`.

### Core Components

- **Superwall.swift**: Main SDK entry point and public API
- **DependencyContainer**: Central dependency injection container managing all core services
- **ConfigManager**: Handles remote configuration from Superwall dashboard
- **PaywallManager**: Manages paywall presentation and caching
- **StoreKitManager**: Handles App Store purchases and transactions
- **IdentityManager**: Manages user identity and attributes
- **NetworkManager**: API communication with Superwall backend

### Key Directories

- `Sources/SuperwallKit/`: Main SDK source code
- `Sources/SuperwallKit/Paywall/`: Paywall presentation, caching, and web view handling
- `Sources/SuperwallKit/StoreKit/`: Purchase flow and transaction management
- `Sources/SuperwallKit/Config/`: Remote configuration and feature flags
- `Sources/SuperwallKit/Analytics/`: Event tracking and attribution
- `Sources/SuperwallKit/Dependencies/`: Dependency injection framework
- `Tests/SuperwallKitTests/`: Unit tests with mocks and test utilities

### Data Flow

1. SDK configuration happens through `Superwall.configure()`
2. Remote config is fetched and managed by `ConfigManager`
3. Paywall requests go through `PaywallRequestManager` -> `PaywallManager`
4. Purchases are handled by `StoreKitManager` with automatic retry logic
5. Events are tracked through the analytics system

### Minimum Toolchain and Platforms

- Xcode 26 / Swift 6.2 (`swift-tools-version:6.2`), iOS 15, macOS 12, watchOS 8, tvOS 15. CI builds iOS (tests), native macOS (tests), Mac Catalyst, visionOS, watchOS and tvOS (`build-platforms.yml`). Apple requires the iOS 26 SDK for App Store Connect uploads, so there's no reason to support older Xcodes.
- Don't add `#if compiler(...)` checks for anything below 6.2; only gate APIs newer than that (e.g. `compiler(>=6.3.2)` for iOS 26.4 StoreKit APIs).
- Don't add `@available`/`#available` checks or fallback branches for iOS 15 or older (StoreKit 2, sheet detents, `UIMenu` buttons and friends are always there).
- The package pins `swiftLanguageModes: [.v5]`. Moving to Swift 6 language mode is a separate change.
- Keep the iOS and macOS deployment targets in `Package.swift` and `project.yml` in sync.

### watchOS and tvOS

- Neither has WebKit, so `#if canImport(WebKit)` marks everything that needs a paywall on screen: the paywall view controller and presentation, debugger, Test Mode, Customer Center, permissions and the SDK's alerts. Build both after any change (`build-platforms.yml` shows the commands); the iOS build won't catch a paywall type leaking into shared code.
- `register` evaluates audience filters, then `finishWithoutPaywallUI` unlocks the feature as iOS does when a paywall fails to load: skipped, or the paywall is fetched and a non-gated feature runs while a gated one gets error 106. No present or dismiss state is sent, so `register` passes the feature block down. Implicit triggers and paywall preloading do nothing.
- When a shared `@available`/`#available` names iOS, also name the matching watchOS and tvOS versions, or the `*` lets them through.
- `TrackingManagerProxy` also builds on tvOS, which has App Tracking Transparency, so the ad consent rule can read the status there. watchOS has none.

### Code Conventions

- 2-space indentation (enforced by SwiftLint)
- Prefer `Logger` over `print` statements (enforced by custom lint rule)
- Force unwrapping allowed but discouraged
- Extensive use of protocol factories for dependency injection
- Uses both StoreKit 1 and StoreKit 2 APIs with abstraction layer

### Version Management

When bumping the version, update both files:
1. `Sources/SuperwallKit/Misc/Constants.swift` (line 21)
2. `CHANGELOG.md` (add new version entry at top)

- Follows semantic versioning
- **Never use an `## Unreleased` heading in `CHANGELOG.md`.** Unreleased changes always live under the next concrete version number (e.g. `## 4.16.4`).
- To pick that number, compare the version on `develop` with the version on `master`:
  - If develop's version is **above** master's, a release is already staged — add your entries to that existing top section. Do not bump again.
  - If develop's version **equals** master's, start the next release: add a new version section and bump both files together (patch/minor/major per the change).
- A release pull request (into `master`) carries the `uitests-required` label, which makes the release run the UI tests first. `label-release-pr.yml` adds it when the pull request is opened; add it yourself if it's missing, and only take it off when asked.

### Testing

- Mock objects follow naming pattern `*Mock.swift`
- Tests are organized to mirror source structure
- Uses combine publishers for async testing
- Core Data testing uses in-memory store


### Testing

- This project uses Swift's Testing framework (not XCTest) for all unit tests.
- Always use the Testing framework when writing new tests.

### Workflows

- When making changes to the SDK, always write a unit test for the new
  functionality.
- Make sure to run the tests, ensuring they pass.
- **ALWAYS run `scripts/lint.sh` after making any code changes to check for formatting issues.**
- **ALWAYS run `swiftlint --fix` on any files that have linting violations.**
- **Remember: No trailing whitespace is allowed on any lines.**
- **Update CHANGELOG.md for customer-facing changes:** Include new API additions, bug fixes, and crash fixes. Focus on what the change does for developers, not internal implementation details. For example: "Added `setIntegrationAttribute()` method to enable setting individual attribution provider IDs" or "Fixed crash when handling expired subscriptions".

### Pull Requests

Before opening a PR, run a code review of the change and fix the bugs it finds. Once it's open, fix
the bugs the review bots report as they come in, or reply to say why not.

When creating PRs, always include the checklist from `.github/PULL_REQUEST_TEMPLATE.md`, and only
tick a box for something that was done:

- [ ] All unit tests pass.
- [ ] All UI tests pass.
- [ ] Demo project builds and runs on iOS.
- [ ] Demo project builds and runs on Mac Catalyst.
- [ ] Demo project builds and runs on visionOS.
- [ ] I added/updated tests or detailed why my change isn't tested.
- [ ] I added an entry to the `CHANGELOG.md` for any breaking changes, enhancements, or bug fixes.
- [ ] I have run `swiftlint` in the main directory and fixed any issues.
- [ ] I ran a code review of this pull request in my coding agent (such as `/code-review` in Claude Code) and fixed the bugs it found.
- [ ] I fixed the bugs the review bots reported on this pull request, or replied to say why not, and will do the same for any that come in later.
- [ ] I have updated the SDK documentation as well as the online docs.
- [ ] I have reviewed the [contributing guide](https://github.com/superwall-me/paywall-ios/tree/master/.github/CONTRIBUTING.md)

### Device IP enrichment

`DeviceIPCollector` owns session-local, timestamped IP observations. Collection is for the
MMP and stays off unless the backend's `attributionOptions.mmp.enabled` is on. The one exception is
AppsFlyer: when an `appsflyerId` integration attribute is set, the IPv4 lookup alone runs, and only
once the device has been seen on IPv6 this session and no fresh IPv4 address is known, and only
`ipV4` is exposed. Nothing is looked up or exposed while `eventTrackingBehavior` is `.none`. Remember the IPv6 sighting for the session: enrichment may not run again, and the
IPv4 address must keep being refreshed for late conversions.
SuperwallKit's privacy manifest doesn't declare IP collection, so apps that turn on the MMP or set an
AppsFlyer ID declare it themselves. Keep collection
independent of enrichment success and purchase/configuration latency, preserve each family
separately, and filter stale cached `ipV4`/`ipV6` fields before exposing device attributes.
The MMP `/api/match` request carries the fresh `ipV4`/`ipV6` observations (`ipAttributesForMMPMatch`),
since it only arrives over one family itself. It waits for due or in-flight lookups, capped at 1.5s,
because paywalls wait on the match at first launch. It rechecks the gates after that wait, since
the app can turn tracking off meanwhile. Request logs reach the app's logging delegate, so
`CustomURLSession.loggableBody` redacts `ipV4`/`ipV6` keys and the match failure log drops them.
Do not add customer attributes or authentication headers to the public IP lookup requests.
The IPv6 lookup must stay on a connection that may only use IPv6 (`NWConnection` with the IP
version set): its host is reachable over both, so `URLSession` could quietly report IPv4.

### Integration device identifiers

AttributionFetcher refreshes IDFV/IDFA/ATT when setting integration attributes and
on app activation after an integration has been configured. Compare the complete
refreshed snapshot, not just provider IDs. Sync device values into user attributes
(the server integration router reads those) only when that snapshot changes, since
every sync costs a `user_attributes` event; explicit nulls clear stale IDs after
ATT revocation. ATT is serialized as a numeric string in integration attributes.
`idfv`, `idfa` and `attStatus` are SDK-owned user-attribute keys — document any
change to that set in the changelog and the online docs. Don't gate the IDFA on
the ATT status: `identifierForAdvertisers` already filters the all-zero id.

### Push notification tokens

`NotificationTokenManager` reports the APNs token and notification permission
in a `notification_token` event, and opens in `notification_open`. The app passes
the token in (`Superwall.setPushToken(_:)`); the SDK never swizzles or registers itself.
Both are `TrackablePrivateEvent`s in the `PrivateSuperwallEvent` namespace, not
`SuperwallEvent`s: they go through the normal event queue but never reach the delegate, implicit triggers or the
on-device placement store, because customers forward delegate events to their
own analytics. Anything sensitive the SDK sends must be a private event. Their
params are sent unprefixed and the events encoder leaves dictionary keys alone,
so the camelCase keys are the wire keys the server reads; don't rename them.
Nothing is sent until the `user_notifications` flag is on, but the state is
persisted in app-specific storage (surviving `reset()`) and flushed when the flag
turns on. The state is re-sent when it or the identity changes, otherwise once a
day.

- The manager keeps its state in a `StateStore` (`NotificationReportingState`),
  changed by `NotificationReportingUpdate` reducers through
  `NotificationTokenAction`s. Everything asked of it runs on its
  `SerialTaskCoordinator`, which is also where storage is read, so the public
  calls never touch the disk or wait on the caller's thread.
- A token event only counts as sent once Superwall has answered for it. One it
  turns down counts too, so it isn't sent again until the state changes or the
  daily heartbeat. The server keeps the token event with the latest `created_at`
  and drops a tie, so a batch that lands late can't undo a newer one and the SDK
  doesn't need to order uploads. It does need each token event's `created_at`
  to be later than the last one's, whatever the device's clock does
  (`lastEventCreatedAt`).
- While `eventTrackingBehavior` is `.none` the one thing sent is an opt-out, and
  only for the token of the newest opt-in handed to the network
  (`uploadedOptIn`). That's remembered from the moment the upload starts, not
  when it's confirmed: the opt-in may have landed without the SDK hearing back.
  It's forgotten once an opt-out of that token sent after it lands. The opt-out
  carries what that opt-in carried, with `enabled` off, never freshly read
  settings, and is the only event given `isSentWhenTrackingIsOff`. An opt-out
  queued with tracking on is dropped with everything else if tracking is turned
  off first, and the refresh after the queue has the new behavior sends that one
  in its place. Don't use the flag for anything that tells Superwall something
  new.
- The registration is saved with the vendor ID of the device the token was
  issued to. A backup restored onto another device brings the file with it, so
  a token saved for a different vendor ID is forgotten on load (the opt-out
  stays).
- It's also saved with the API key of the project the SDK was configured with.
  Another project has been sent nothing, so on load with a different key what
  was sent (`lastSent`, `uploadedOptIn`) and the held opens are forgotten, and
  the token and opt-out are sent to the new project.
- Opens that arrive before config are saved and sent, with the time of the tap,
  once config arrives, on a later launch if need be.
- The public calls are static and go through `NotificationCallRouter`, which
  keeps a token, opt-out or open passed in before `Superwall.configure` and
  hands it to the configured SDK's manager. Don't make them instance methods or
  call the manager of `Superwall.shared` from them: before configure, `shared`
  asserts in a debug build and is a throwaway instance in a release one.
- The collector routes both events by name alone, so a customer placement called
  `notification_open` or `notification_token` is routed with them. That's for
  the collector to tell apart (`$is_standard_event`); rejecting the names in the
  SDK would break apps already using them as placements. That's why they're in
  `PrivateSuperwallEvent.names`, which keeps their parameters out of request
  logs, but not in `reservedNames`, which `track` turns down.

### Event queue

`PlacementsQueue` sends events in batches, one request per user. `Network.sendEvents` answers with
an `EventsDelivery`, and a batch that failed for a reason that can pass goes back in the queue in
the order it was queued and goes with the next flush. `notSent` (no connection, the collector's
host not found) is tried for as long as the session lasts, since it costs the servers nothing.
`failedForNow` (a timeout, a 5xx or another status worth sending again) is only tried
`maxFailedUploadCount` times, so a request the collector keeps failing on doesn't add to its load
all session. A batch the collector turned down, or answered in a way that doesn't say what it took,
isn't sent again. The events are kept in memory only, up to `maxQueuedEventCount`, oldest dropped
first. An event tracked with a delivery handler is never put back: its owner is told it failed and
decides. A batch in flight when the tracking behavior empties the queue is dropped when it fails
(`discardCount`), as it would have been in the queue.

### State stores

Stateful parts of the SDK follow the same shape as Android's `misc/primitives` (compare with the
matching Android `*State.kt` when changing one):

- **State** is a struct, apart from the class that owns it. Use enums with associated values so
  impossible combinations can't be built (a completion can't exist without a purchase, a
  dismissal result can't exist outside a dismissal). Compute derived values instead of storing
  them twice.
- **Updates** are the only way the state changes: a `Reducer` enum whose cases are named events
  (`checkoutClosed`, not `setCheckoutOpen(false)`), pure, each one tested, plus the combinations
  that matter.
- **Actions** are a closed `StoreAction` enum. They're the only place side effects start. An action
  that needs to report back returns a value from `dispatch`, read in the same locked step, so
  callers never update and then read the state in a second call.
- **Side effects** are methods on the action's Context protocol: storage, tracking, publishing,
  delegate calls, main-thread hops. The protocol is the full list, and tests use a fake that
  records the calls. Anything that may wait runs through `deferUntilUnlocked`.
- **Ordering:** synchronous work goes through the store's lock. Async work that must not overlap or
  must keep its order (StoreKit, the network, the paywall page) runs on a `SerialTaskCoordinator`
  owned by the same object, so one async action finishes before the next starts, like Android's
  `SequentialActor`. Don't use a Swift `actor` for this: it lets other calls in at every `await`.
- Read part of the state with `store.read { }` when a copy of the whole state could outlive a
  removal and become the last owner of something that must be released in a certain place.
- **Other parts of the SDK** are reached through the Context too, reads included, so a test can
  answer for them. A flow with a separate real context (`AppTransactionContext`,
  `AppRestoreContext`) keeps its managers there. An owner that is its own context, as
  `IdentityManager` is, asks other managers through `SdkContext`, whose real implementation holds
  them weakly; add a method there as more parts need each other. Give each method one meaning
  ("wait for the config", not "the config manager") and expose only what's read (`paywallOptions`,
  not all the options). Not everything has moved yet: `IdentityManager` still holds storage and the
  web entitlement redeemer, and `TransactionManager` the factory it gets the purchase store from.

### Moving a part of the SDK onto a store

Go one part at a time, and keep the public API the same so the change can be undone on its own.

1. Before changing anything, write tests for that part's current behavior through its public
   methods, and get them passing against the old code.
2. Gather its state into one struct, its changes into `Reducer` cases, its side effects into a
   Context protocol, and hook the old public methods up to the store.
3. Run the tests from step 1 without changing what they check, then add tests for each reducer,
   each action and the context fake. A test may only change where the move forces it to, such as
   a test hook that moved onto the context.
4. Don't fix bugs in the same pull request. A bug the move turns up goes in a pull request of its
   own, before or after, so undoing the move doesn't bring the bug back. A test from step 1 that
   only passes because of a bug is marked with `withKnownIssue` and fixed in that pull request.
5. Leave the parts that drive UI (paywall views, alerts, presentation) until the parts they depend
   on have moved.

### Identity store

`IdentityManager` keeps its state in a `StateStore`, guarded by one recursive lock. Identity
actions, reducers and store observers run with that lock held, so they must never wait on another
thread: no `queue.sync`, semaphores, `DispatchQueue.main.sync`, or calls into objects that do. A
thread reading the identity may hold what they'd wait for, and the two deadlock. Storage writes are
fine (they hand off to a background queue). Anything that can wait, such as resetting the rest of
the SDK, goes in `deferUntilUnlocked`; async work starts in a `Task` through `sideEffect`.
`IdentityResetHandling.attributesKeptAcrossReset()` runs before the lock is taken and
`identityDidReset()` after it's released; neither may change the identity.

`identify` and `reset` also hold `userChangeLock`, taken before the store lock, until their
deferred cleanup (wiping storage and caches) has finished, so user changes on different threads run
one after another. That cleanup waits on other objects' queues, so nothing those queues run, and no
action or observer, may call `identify` or `reset`: that would wait on the lock it's already behind.

### User seeds

`user.seed` is derived from the user ID when `SuperwallOptions.enableUserIdSeed` is on or, with it
off, when the remote `enable_userid_seed` flag is. With the option on, `identify` sets the seed in
the same update as the user ID, so the two are saved and tracked together. With it off, the seed
waits on the config: `IdentityState.seedAwaitsConfig` is saved until the config has answered, and
if it doesn't arrive, `configure()` asks again on the next launch (`.resumeSeed`). Keep the SHA256
bucket algorithm and the same-user identify early return: a user identified before either switch
was on keeps their seed. Anonymous and reset seeds stay random.

### Config store

`ConfigManager` keeps the config in a `StateStore` too, changed only by `ConfigUpdate` reducers.
`configState` is a copy sent to subscribers after the lock is released, so it can briefly lag:
subscribe to it to hear about changes, but read `configManager.config` (or the factory's
`currentConfig()`) for the current value. Fetches and refreshes run one at a time on a
`SerialTaskCoordinator`. An operation on it must never `await` the coordinator's `run` or `flush`,
directly or through `fetchConfiguration()`/`refreshConfiguration()`: it would wait on work queued
behind itself. Use `enqueue` for follow-up work, as the fetch does for its refreshes.

### Paywall view controller cache store

`PaywallViewControllerCache` keeps its controllers and the key of the one on screen in a `StateStore`,
changed only by `PaywallViewControllerCacheUpdate` reducers, applied by
`PaywallViewControllerCacheAction`s (save, remove, `removeAll`, unload, presented, dismissed). The reducers
keep the on-screen key pointing at a cached controller: removing or replacing that controller clears
it, and marking a controller that isn't the one cached under its key as presented sets nothing.
The one exception is a controller an unload dropped: the app or a presentation may still hold it,
so the state remembers it without keeping it alive (`unloaded`), and if it appears before anything
else is cached under its key it's cached again and marked as on screen. A removed controller isn't
remembered, since a config refresh removes one whose paywall is out of date, and `removeAll` forgets
the remembered ones, so a reset doesn't bring one back.
Otherwise a controller saved later under the key would be taken for the one on screen and survive
`removeAll`. An action that drops a
controller hands it to `release` with `deferUntilUnlocked`, which lets go of it on the main thread.
Never let a controller's last reference go with the store locked or off the main thread, since that
tears down its views. Read the cache through `store.read`, never `store.state`: a copy of the
controllers can outlive a removal on main and become a controller's last owner on another thread.
A paywall reports its own appearing and dismissal with itself (`markPresented`, `markDismissed`);
there's no way to mark one by key alone. One that finishes closing after another appeared leaves the
other marked as on screen, and a controller the app still holds after a newer one replaced it in the
cache isn't taken for the new one.

### Preloading and unloading paywalls

`preloadAllPaywalls()`, `preloadPaywalls(forPlacements:)`, `unloadPaywalls(forPlacements:)` and
`unloadAllPaywalls()` each add one operation to `ConfigManager.preloadingCoordinator`, from the
calling thread, so they run in the order the app calls them. Don't wrap one in a `Task` or run it
off that queue: an unload that overtakes an earlier preload finds nothing to remove, and the
preload then leaves its paywalls loaded. Unloading by placement removes the paywalls the user is
assigned to in any audience of those placements, whether or not they'd be preloaded, and doesn't
check whether another placement shows the same paywall. It drops only view controllers
(`PaywallViewControllerCache.unload`), never one in a presentation (`isInPresentation`: asked to be
shown, on screen or still closing), and keeps the fetched `Paywall`, so loading again needs no
request. Controllers are matched by paywall id, not cache key, because the key holds the locale the
paywall was loaded with. Each controller's own state is read before the cache is locked, and the
`unload` action then removes only the ones still cached, in one step.

### Entitlements store

`EntitlementsInfo` keeps the entitlements in a `StateStore` (`EntitlementsState`): the by-product
map, granted entitlements, the assigned subscription status, the test-mode override as of the last
change (`TestModeOverride`) and the grant warning (`GrantWarning`). The published status
(`Superwall.subscriptionStatus`), `active`, `all` and `inactive` are computed from those on each
read; don't store anything derived from the status or from `isActive`, or it can fall behind.
`EntitlementsUpdate` cases are named events (`developerAssignedStatus`, `grantsChanged`, ...).
Changes go through the closed `EntitlementsAction` enum, and its side effects are the methods of
`EntitlementsContext`, which `EntitlementsInfo` implements: saving, the warning log (deferred until
unlocked), and queuing each change as an `EntitlementsPublication` that's delivered in order once
the store is unlocked. The test-mode override is read inside the action, with the store locked, so
the writer that publishes last read it last; don't read it before dispatching. `Superwall` is the
`EntitlementsPublishing` receiver: it emits `$subscriptionStatus` and `statusWithGrants`, and
rebuilds `customerInfo` from the publication's `after` state, never by reading the store again.
`web` still reads the saved redeem response, outside the store. The saved grants and product map are
read on a background queue that starts in `init`, never on the thread that creates the object;
`store` waits for that read, so nothing sees them empty. Go through `store`, not `loadedStore`.
`TestModeManager.overriddenSubscriptionStatus` reads test mode and its status in one locked step.

### Test mode store

`TestModeManager` keeps test mode in a `StateStore` (compare with Android's `TestModeState.kt`).
`TestModeState.mode` is `.inactive`, or `.active` with the reason and a session: products, free
trial override, and one `entitlements` value, `.untouched` until the tester chooses or buys
something, then `.kept(Set<Entitlement>)`. The entitlement IDs, the subscription status and the
customer info test mode keeps are all worked out from it, never stored. `TestModeUpdate` reducers are
the only way it changes; everything but `activated` leaves an inactive state alone, and
`deactivated` drops the whole session. A purchase adds the bought entitlements as subscribed and
keeps the others as the tester set them.

Changes go through `TestModeAction`s (`testModeManager.dispatch`), which return the state before and
after in one locked step: use `justActivated`/`justDeactivated` rather than reading `isTestMode`
again. Purchases, restores and the modal's result are dropped while test mode is off. Every change
to the kept entitlements saves whether one is active (`saveHasActiveSubscription`), since the next
launch reads that to tell a test status from a real subscription. Side effects
are the `TestModeContext` methods. `clearSavedSettings` runs through `deferUntilUnlocked`, because
removing a `UserDefaults` key calls the app's observers on the spot. The status and customer info
reach the rest of the SDK through
`publishOverrides`/`publishTestModeEnded`, which queue sends on the manager's `SerialTaskCoordinator`.
Each send reads the session when it runs, so a send queued before test mode turned off sends nothing.
Callers that need the send to have landed `await finishPublishing()`, as `processConfig` does
before loading real purchases.

With a purchase controller the app owns the assigned status, so test mode never writes it. The sink
publishes `SubscriptionStatusChange.testModeChange`, which only reads test mode's override again, and
publishes it once more when test mode ends, so the status goes back to what the controller last
assigned. Without a purchase controller the sink assigns the test status, and `.inactive` when test
mode ends, before the real purchases load.

The modal is how the status first gets set in test mode, which loads no real purchases. When it
can't be shown (UIKit refuses it, it never appears, or there's no window to show it on), the saved
settings are applied instead, so the status is never left unset.

### Observer mode store

`ObserverModeTracker` keeps what observer mode remembers in an `ObserverModeState`: the StoreKit 1
products being purchased, the StoreKit 2 transactions already handled, and `LegacyRecording`
(whether the transactions from before observer mode were recorded; detection doesn't run until
they are). `ObserverModeUpdate` events are the only changes, and `ObserverModeAction`s the only
place they're applied: each checks and changes the state in one locked step and returns an
`ObserverModeOutcome`, so two threads can't both act on one purchase. Side effects are the
`ObserverModeContext` methods (saving, starting to observe, tracking, reading StoreKit); the tracker
is the real context and tests use a fake. Saving runs with the lock held so saves keep their order.
Starting to observe and tracking are queued on the tracker's `SerialTaskCoordinator`, which also
runs legacy recording and detection one at a time. Starting to observe is queued with the lock held,
in the step that claims the purchase, so a call that finds it already claimed can wait for it;
tracking is deferred until unlocked. Nothing on that lane may `await` its `run` or `flush`,
including `detectUnobservedTransactions()` and `observeSK1Purchase(ofProductId:)`.
What earlier launches saved is read on a background queue that starts in `init`, never on the thread
that creates the tracker; `store` waits for that read, so nothing sees the state empty. Go through
`store`, not `loadedStore`.

- An empty StoreKit read only forgets the transactions that were handled when the read started,
  so a Superwall purchase finishing meanwhile stays handled.
- The "purchase in progress" check is repeated inside the claim, since a purchase can start while
  StoreKit is being read. It reads `PurchasingCoordinator.hasPurchaseInProgress`, which doesn't
  wait.
- Every StoreKit 1 `.purchasing` callback waits for the purchase to be observed, not only the one
  that claimed it, since the purchase's result may be next in the same callback.

### Purchase and restore stores

`PurchasingCoordinator` keeps the purchase flow in a `StateStore<PurchaseContext, PurchaseState>`.
`PurchasePhase` is `idle`, `awaitingResult(completion)` (a StoreKit 1 purchase with no purchase begun)
or `inFlight(purchase, completion?)`, and `PurchaseMethod` says whether it's a StoreKit/purchase
controller purchase or a custom store checkout. Each `InFlightPurchase` has an id: whoever handles a
purchase ends it with `finish(purchase)`, which does nothing once another purchase has begun. Read
`coordinator.purchase` once and pass it on, never `source` then `product`. A `PurchaseAction` that
drops a waiting StoreKit 1 completion resumes it as cancelled, so a purchase can't wait forever.
Results and StoreKit lookups go through the `PurchaseContext` protocol. `TransactionManager.purchase`
and `RestoreFlow.restore` each run on their own `SerialTaskCoordinator`. A call made from inside one
(the app's purchase controller calling `Superwall.purchase` or `restorePurchases` from its own
purchase or restore) runs straight away, through a task-local flag and the "purchase function with a
purchase controller" check. Don't make that inner call wait on the queue, or it deadlocks.
`RestoreFlow` has no state; everything it causes goes through `RestoreContext`. Everything
`TransactionManager` reads from or causes in the rest of the SDK (product lookups, trial checks,
buying, tracking, alerts, redeeming) goes through `TransactionContext`; add a method there rather
than calling `Superwall.shared` or a manager from `TransactionManager`. The paywall a purchase or
restore came from is a `PurchasingPaywall`, the short list of what both flows ask of it (loading
state, page messages, alerts, marking a purchase complete). `PurchaseSource.internal` and
`RestoreSource.internal` carry it, so tests pass a fake; add to that protocol rather than casting
to `PaywallViewController`. Dismissing stays on the contexts, since it goes through the SDK. The one
thing `TransactionManager` reaches directly is the `PurchasingCoordinator`, which is the purchase
store itself. `TransactionManager.init(context:restoreContext:factory:)` takes both contexts; the
other init builds the real ones. Tests watch what the real ones track by replacing their
`trackEvent`. `ObserverModeTracker` decides which of the app's own purchases to track, then hands
each to `observeSK1Transaction` or `logObservedPurchase`. The second ends the purchase it tracks
with `finish`, or later purchases the app makes are skipped.

### Paywall view store

`PaywallViewController` is the `PaywallViewContext` of a `PaywallViewStore`. Its state
(`PaywallViewState`) holds the paywall, the claims (`currentClaim` and `HandedOut`), the
presentation `Phase` (idle, requested, appearing, presented, dismissing), the `Browser` (with the
`CheckoutSheet` and what settled it), the teleport its page has still to report on (`unsettledTeleportId`)
and the loading state. Request and occurrence are read from the
claim; `isPresented`, `isBrowserOpen`, macOS `isClosing` and friends are computed from the phase.
Publishers, dismiss completions, views, timers and tasks stay on the view controller. Safari doesn't
always report it closed (never on visionOS), so a link or checkout is only refused while a browser
is really on screen (`isBrowserOnScreen`); a browser the state has open that isn't is forgotten.
The same check decides whether the paywall's view going away is a browser covering it or a
dismissal to report. When the paywall or a view controller it's inside is being dismissed
(`isLeavingScreen`), it's a dismissal even with the browser still presented: UIKit keeps Safari as
the presented view controller while both go, and an embedded paywall isn't itself the one being
dismissed.

- Change the state only by dispatching a `PaywallViewAction`: `.event(update)` for a plain
  `PaywallViewUpdate`, or a named action for anything with side effects. A store observer
  publishes every loading state write (even an unchanged one, as `@Published` always did) through
  `publishLoadingState`, which delivers on the main thread through `OrderedDelivery` once the
  store is unlocked.
- Side effects are `PaywallViewContext` methods, run through `effect` once the store is unlocked.
  Add a method there (and to the test fake) rather than calling UIKit, the delegate, storage or
  tracking from an action.
- Use what `dispatch` returns (`Outcome`) instead of reading the state again after an action.
  Read with `store.read` rather than copying the whole state when you need one field.
- Each presentation has an id. A dismissal finishes on the `dismissalCoordinator` and reports to its
  own presentation only: if the paywall is shown again before it finishes, the old presentation
  moves to `supersededDismissals` and the new one is left alone.
- The public `loadingState` mirrors the store and can briefly lag it; SDK code changes it with
  `updateLoading(_:)` and a named `PaywallLoadingChange`, and reads the store to decide things.
- An app can show a `getPaywall` view controller as a window's root and close the window without
  clearing it. On Mac Catalyst, once the page has had a mouse click, WebKit keeps that window alive
  until the next click, UIKit never says the paywall's view went away, and the window takes its
  root's view out of whichever window it's in by the time it's released, leaving that one empty. So
  `set(request:paywall:...)` calls `stopBeingRootOfOffScreenWindow()` before it reads whether the
  paywall is active: a window with no scene, or a hidden one, gives the paywall up and the
  presentation it had is ended by hand. A window that's on screen is left alone.
- `paywall_close` is tracked in a task, and the paywall can be showing again for another request
  before it runs. `trackClose` is given the presentation and the paywall as they were when it went
  off screen, and `closeInfo` builds the info from those, never from the live `info`. Only the close
  reason is read late: a sheet swiped away is asked to dismiss after it has gone.

### Saved placements

`CoreDataManager` saves when each placement happened, so audience filters can count it or tell how
long ago it last happened. Only the name and time are saved. The `parameters` column stays in the
model but is written empty, so the store needs no model migration. Preloading and loading placements
(`CoreDataManager.unsavedPlacementNames`) aren't saved or counted, and the dashboard doesn't offer
them in audience filters; keep the two lists in step. `trimSavedPlacements` cleans up a store written
by earlier versions once, then saves `savedPlacementsTrimVersion` in the store's metadata; raise that
number when adding to the unsaved names, so stores are cleaned again. The trim works in small steps
on the context that saves placements, each queued behind whatever is waiting, because the whole of it
takes seconds on a large store. Don't turn it into one long block: placements saved at launch and
`reset()` would wait for it. Each search for placements that still have parameters starts after the
last one found, so it never reads the ones already emptied again. Giving the freed space back means rewriting the whole store, which can't
be split up, so it waits until the app goes to the background (`reclaimSpaceIfNeeded`) and asks the
system to keep the app awake for it. It counts as done once SQLite has moved the rewrite into the
main file (an empty -wal file), never by the file getting smaller: a new install has nothing to give
back. Something reading the store at that moment makes it fail without an error, so it's tried again
the next time, up to `spaceReclaimAttempts` times.

### Native macOS

- `PlatformViewController` is the public `NSViewController`/`UIViewController` alias. AppKit implementations live under `Misc/Platform` and platform-specific `AppKit` folders. Keep UIKit behavior behind compile-time guards.
- `SuperwallKitMac` in `project.yml` builds the Mac framework and runs `Tests/SuperwallKitMacTests`. Use `xcodebuild -project SuperwallKit.xcodeproj -scheme SuperwallKitMac -destination 'platform=macOS' test CODE_SIGNING_ALLOWED=NO` after `xcodegen`. The SDK minimum is macOS 12; the test runner requires macOS 14 with Xcode 26.
- Paywall overlays use SDK-owned child windows, never add subviews directly to a customer's SwiftUI hosting view. Required host dimensions prevent cached `preferredContentSize` from resizing the window. Remove old web-view constraints when reusing a controller across styles.
- Native Mac device identity is an app-scoped persistent UUID, not Apple's IDFV. Do not forward it as `idfv` to attribution partners. Native macOS skips MMP install matching until the backend accepts a Mac platform; never send it as an iOS install.
- A Mac app's receipt is at `_MASReceipt/receipt` in every kind of build, so the iOS `sandboxReceipt` path check can't work there. Until `AppTransaction` answers, `MacBuildSignature` decides `isSandbox` on macOS and Mac Catalyst from how the app is signed: a TestFlight or development certificate, or the `get-task-allow` entitlement Xcode adds to a build it runs, is sandbox. Anything else is released, Developer ID and unsigned apps included, so don't turn it into "not the Mac App Store" or "no certificate".
- Native teleport returns forward the page waiting-screen and return functions directly. iOS snapshot/background-task handling stays in the UIKit implementation; Mac pages keep rendering when the browser opens. Keep the page-function names and legacy fallbacks shared.
- See `Sources/SuperwallKit/Documentation.docc/macOS.md` and `Examples/macOS` for platform behavior and integration instructions.
