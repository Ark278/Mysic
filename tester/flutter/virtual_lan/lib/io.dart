/// Stands in for `dart:io` in the tester build. Everything the browser cannot
/// do (files, servers, sockets, interfaces) is replaced; the rest, such as
/// exceptions, `HttpStatus` and the interfaces themselves, is the real thing.
library;

export 'dart:io'
    hide
        Directory,
        File,
        FileSystemEntity,
        HttpClient,
        HttpConnectionInfo,
        HttpRequest,
        HttpServer,
        InternetAddress,
        NetworkInterface,
        Platform,
        ServerSocket,
        Socket,
        WebSocket,
        WebSocketTransformer;

export 'src/files.dart';
export 'src/http.dart' show HttpClient, HttpConnectionInfo, HttpRequest, HttpServer;
export 'src/platform.dart';
export 'src/sockets.dart' show InternetAddress, NetworkInterface, ServerSocket, Socket;
export 'src/web_socket.dart';
