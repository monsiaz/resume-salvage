<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/header-dark.svg">
  <img src="assets/header-light.svg" alt="resume-salvage" width="880">
</picture>

# resume-salvage

`resume-salvage` is a Swift package that downloads large files on a `URLSession` and keeps the bytes already on disk when a server refuses to resume: a signed link expired while the download was paused, the server answers 403, and only the end of the file is fetched again, through a fresh link.

It ships a second library, `FaultServer`: a local HTTP server for tests that drops, stalls, corrupts, shortens or lengthens a body, answers any status and signs links that expire.

In the app this mechanism was extracted from, a plain resume was proven on a Mac at 81.3 % of a multi-gigabyte file with the SHA verified, and in the simulator; nothing was proven on an iPhone (11 December 2026). The refused-resume path was added and tested there on 13 December. The code here was written for this repository.

## Input and output

Input: a file as a URL, its size and its SHA-256, a destination, a work folder, a `URLSessionConfiguration`, and a source of fresh links. Output: an `AsyncStream` of progress that ends with the verified file at its destination, a pause or an error.

### The downloader

A file is a URL, a size and a SHA-256. The link source is a protocol, asked before the first request and after each refusal:

```swift
import ResumeSalvage

struct LinksFromMyAPI: FreshURLProvider {
    func freshURL(for file: RemoteFile) async throws -> URL {
        let endpoint = URL(string: "https://example.com/api/links")!.appending(path: file.url.lastPathComponent)
        let (body, _) = try await URLSession.shared.data(from: endpoint)
        return try JSONDecoder().decode(URL.self, from: body)
    }
}

let downloader = SalvagingDownloader(
    directory: URL.applicationSupportDirectory.appending(path: "downloads"),
    configuration: SalvagingDownloader.backgroundConfiguration(identifier: "com.example.app.downloads"),
    links: LinksFromMyAPI()
)
await downloader.start()

let file = RemoteFile(
    url: URL(string: "https://example.com/maps/region.bin")!,
    size: 4_212_345_678,
    sha256: "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
)
let destination = URL.documentsDirectory.appending(path: "region.bin")
for await status in await downloader.download(file, to: destination) {
    switch status {
    case let .progress(bytesReceived, total): print("\(bytesReceived) of \(total)")
    case let .finished(installed): print("verified, at \(installed.path)")
    case .paused: print("paused")
    case let .failed(error): print("failed: \(error)")
    }
}
```

| Call | Effect |
|---|---|
| `start()` | Matches the tasks the system kept with the records in `directory`, starts again what has no task, and returns the unfinished downloads. Paused ones stay paused. `download` calls it when the app did not. |
| `download(_:to:)` | Starts the download, or joins the one already under way to that destination. The stream ends with `finished`, `paused` or `failed`. |
| `pause(downloadTo:)` | Stops the task and keeps the system's resume data. `download` continues it, in this launch or a later one. |
| `cancel(downloadTo:)` | Stops the task and deletes what was fetched. |
| `finishBackgroundEvents()` | Returns once the events the system queued while the app was not running are handled. |

Links that do not expire need no provider: the default, `DirectLinks`, answers with the file's own URL. Any `URLSessionConfiguration` works; `backgroundConfiguration(identifier:)` is a background one with `sessionSendsLaunchEvents` on and `isDiscretionary` off.

With a background session, the app delegate hands its completion handler over once the downloader is done:

```swift
func application(
    _: UIApplication,
    handleEventsForBackgroundURLSession _: String,
    completionHandler: @escaping () -> Void
) {
    Task {
        await downloader.finishBackgroundEvents()
        completionHandler()
    }
}
```

### The test server

```swift
import FaultServer

let archive = Data(repeating: 7, count: 100_000)
let server = try FaultServer(files: ["backups/archive.zip": archive], requiresSignature: true)
let base = try await server.start()        // http://127.0.0.1:<free port>
defer { server.stop() }

server.inject(.drop(afterBytes: 60000), .status(503), on: "backups/archive.zip")
let link = server.signedURL(for: "backups/archive.zip", under: base, lifetime: .seconds(30))
server.expireSignedLinks()

// run the code under test, then look at what the server saw
server.requests.map(\.status)              // [403]
```

It listens on the loopback interface only, serves each file with an `ETag` and `Accept-Ranges`, and honours `Range: bytes=<start>-` when `If-Range` is absent or names the current entity tag. Each injected fault applies to one request, in order:

| Fault | The request gets |
|---|---|
| `.drop(afterBytes:)` | The headers and that many bytes, then a closed connection. |
| `.stall(afterBytes:)` | The headers and that many bytes, then silence on an open connection. |
| `.corrupt` | The body with its first byte flipped. |
| `.shorten(by:)`, `.lengthen(by:)` | A shorter or longer body, with a `Content-Length` that agrees with it. |
| `.status(_:)` | That status and an empty body. |
| `.ignoreIfRange` | The range it asked for, even when `If-Range` names another version. |

`requiresSignature: true` makes every file answer 403 unless the URL comes from `signedURL(for:under:lifetime:)` and is still good. `expireSignedLinks()` ends every link at once, which keeps a test independent of the clock. `replace(_:with:)` swaps a file and so changes its entity tag. `requests` lists each request with its path, signature, `Range`, `If-Range` and the status answered.

## Stack and requirements

- Swift 6.1 or later (built with 6.1.2 and 6.3.3), iOS 18 or macOS 15
- Foundation (`URLSession`), CryptoKit, and Network for the test server. No package dependency.
- A server that sends an `ETag` and accepts `Range` with `If-Range`

### Install

```swift
dependencies: [
    .package(url: "https://github.com/monsiaz/resume-salvage", from: "0.1.0"),
],
targets: [
    .target(name: "App", dependencies: [
        .product(name: "ResumeSalvage", package: "resume-salvage"),
    ]),
    .testTarget(name: "AppTests", dependencies: [
        .product(name: "FaultServer", package: "resume-salvage"),
    ]),
]
```

## Run

The package has a demo that plays the expired-link case against `FaultServer`, on an 8 MB file:

```console
$ git clone https://github.com/monsiaz/resume-salvage && cd resume-salvage
$ swift run --quiet salvage-demo --help
Usage: swift run salvage-demo [pause|drop] [--background]

Downloads an 8 MB file from a local server whose signed links expire mid-transfer,
then prints the requests the server received.

  pause         the download is paused at 5 MB, the links expire, the download continues (default)
  drop          the connection drops at 5 MB, the links expire, the transfer is tried again
  --background  use a background URLSession instead of a foreground one
```

It exits 0 when the file is installed and verified, 1 when the download failed, 2 on bad usage.

### Development

```sh
swift build
swift test
```

To run the suite in a simulator: `xcodebuild test -scheme resume-salvage-Package -destination 'platform=iOS Simulator,name=iPhone 17'`.

## Result

A pause at 5 MB, every link expired, then the download continues:

```console
$ swift run --quiet salvage-demo
maps/region.bin: 8000000 bytes behind signed links, foreground session
paused after the server stalled at 5000000 bytes, then every link expired

GET link 1  whole file              200
GET link 1  Range: bytes=5000000-   403
GET link 2  Range: bytes=5000000-   206

installed region.bin: 8000000 bytes, SHA-256 verified
```

The second request is the system's own resume, on the link stored in its resume data. The third is this package: a new link, the same offset, and 3 MB transferred where a plain restart transfers 8.

A background session gives the same three requests for a pause (`swift run --quiet salvage-demo pause --background`). It does not for a dropped connection, because the system retries by itself and the app never holds resume data:

```console
$ swift run --quiet salvage-demo drop --background
maps/region.bin: 8000000 bytes behind signed links, background session
connection dropped at 5000000 bytes, then every link expired

GET link 1  whole file              200
GET link 1  Range: bytes=5000000-   403
GET link 2  whole file              200

installed region.bin: 8000000 bytes, SHA-256 verified
```

The file still arrives verified, through a fresh link, but all of it is fetched again. See [Limits](#limits).

### How it decides

One download task per file, named in its `taskDescription` by a hash of the destination path. The work folder holds one record per unfinished download, its resume data, the kept head and the file waiting for verification.

**Before a resume.** When a transfer is about to start from the system's resume data:

1. The data is decoded with `NSKeyedUnarchiver` and three keys are read: `NSURLSessionResumeBytesReceived`, `NSURLSessionResumeEntityTag` and `NSURLSessionResumeInfoTempFileName`.
2. The temporary file is looked for under that name in the process's temporary directory and in each folder of `Caches/com.apple.nsurlsessiond/Downloads`.
3. If it holds at least the bytes the data claims, it is cloned into the work folder (`clonefile`, or a copy where the volume cannot clone) and the clone is cut to the claimed bytes. That is the head.

If a key is missing or has another type, or the file is not found, there is no head and the resume starts anyway. The head is a clone because a refused resume empties the system's file in place: on macOS 26.5 a hard link made before the resume had 0 bytes after it, a clone kept its 5,000,000.

**After a refusal.** A 4xx answer to a resumed transfer is read as "this link is no longer good". The provider is asked for a fresh link. With a head, the request carries `Range: bytes=<offset>-` and `If-Range: <entity tag>`, and the answer decides:

| Answer | Result |
|---|---|
| 206, `Content-Range` starts at the offset, `ETag` equals the kept entity tag, and the head has exactly the offset size | The body is appended to the head. |
| 200 | The body replaces everything and the head is dropped. |
| Any other 2xx, or a 206 that fails one of the three conditions | `DownloadError.resumeMismatch`. The head is dropped and the file starts again from zero. |

Without a head the fresh link is asked for the whole file.

**Other answers.**

| Event | Reaction |
|---|---|
| 401 or 403 on a transfer that was not resumed by hand | A fresh link and the same request again. Counts as a failure. |
| Any other 4xx on such a transfer | The download fails with `http(status:)`. |
| 5xx, a network error, `resumeMismatch` | Another try after `retryDelay` (2 seconds by default), from the system's resume data when the error carried some. |
| A transfer of a tail fails | The same tail is asked for again onto the same head; its own resume data is not used. |
| More bytes than the declared size | The task is cancelled and the download fails with `exceededDeclaredSize`. |
| The third failure of one download | The stream ends with `failed`. After a network error the record and the resume data stay, and `download` or the next `start()` continues. |

**Verification.** A finished body is checked for the declared size, then the declared SHA-256, and only then moved to the destination. On a mismatch the file is fetched again from zero, once. A second mismatch fails the download with `sizeMismatch` or `checksumMismatch` and leaves nothing at the destination.

## Limits

- **Undocumented internals.** The salvage reads three undocumented keys of the resume data and a system cache path. Apple can change either in any release, and its documentation calls resume data a token to hand back to `URLSession`. When the keys or the file cannot be read, the code falls back to a plain restart: the file is fetched again from zero through a fresh link. That fallback is tested.
- **App Review.** Whether an app that reads these keys and that cache folder passes App Review was not checked.
- **Where it has run.** macOS 26.5, the macOS 15 runner of the CI and the iOS 26.5 simulator. It has not been run on a physical iPhone, and nothing here says how `nsurlsessiond` behaves on a device.
- **What the tests cover.** The test suite runs on foreground sessions, with resume data the system produced for a dropped or paused transfer against `FaultServer`: reading the three keys, cloning the head, the refused resume, the fresh link, the 206, 200 and mismatch answers, verification, pause, cancel and a second downloader taking over a work folder. The suite passes on macOS and in the simulator.
- **What the tests do not cover.** A background session. The two background runs in the example above were done by hand with `salvage-demo` on macOS, from a command-line process. The suite does not exercise a task that outlives the process and is matched again by `start()`, an app relaunched by the system for session events, or `finishBackgroundEvents()` against a real background session.
- **Salvage needs resume data in the app's hands.** That happens after `pause`, and after a failure the session reports with resume data. On a background session the system retries a broken connection by itself; if the link has expired by then, the server refuses, the system empties its file, and the app only learns of the 403. The download then restarts from zero with a fresh link.
- **Server requirements.** The server must send an `ETag` and accept `Range` with `If-Range`. A storage service that changes the entity tag between two signings of the same object will answer 200 and send the whole file.
- **Scope.** SHA-256 only. One download per destination path. No queue or concurrency limit of its own. The work folder must be on the volume of the destinations.

### What else exists

Searched on 24 December 2026: three web searches, GitHub repository search and GitHub code search for the resume data keys.

| What | What it does | Where it stops |
|---|---|---|
| [Apple, Pausing and resuming downloads](https://developer.apple.com/documentation/foundation/pausing-and-resuming-downloads) | The supported path: keep the resume data, hand it back with `downloadTask(withResumeData:)`. Background sessions resume by themselves. | Says nothing of a resume the server refuses. |
| [Tiercel](https://github.com/Danie1s/Tiercel) | A general download framework for iOS: background sessions, relaunch recovery, resume data kept on disk, task management. | Resumes through the system's resume data only. I found no `If-Range` request in its sources. |
| [Harbor](https://github.com/thsnkhn/harbor) | A macOS download manager (GPL-3.0). Its `DirectDownloadRecoveryStore` is the closest code I found: it reads the same keys, moves the system's partial file into its own store and continues with `If-Range`. | It is an app, with the recovery code inside it. The import requires the URL in the resume data to equal the download's URL, and it looks in the process's temporary directory. |
| [background_downloader](https://github.com/781flyingdutchman/background_downloader) | A Flutter plugin. Its iOS side reads `NSURLSessionResumeBytesReceived` to count progress across retries. | Does not keep the partial file. |

The code search for `NSURLSessionResumeBytesReceived` in Swift returned 20 files, most of them reading the byte count for a progress bar. I found no Swift package that keeps the partial file across a refused resume and continues through another link. If one exists, open an issue and I will link it here.

`FaultServer` overlaps with general HTTP mocks. It exists because the cases above need a real socket: a connection that closes mid-body, resume data the system writes itself, and links that expire between two requests.

## Licence

MIT, see `LICENSE`. [Simon Azoulay](https://azcode.tech).
