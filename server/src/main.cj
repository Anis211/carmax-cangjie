package carmax_server

import std.net.*

const PORT: UInt16 = 8080

main(): Unit {
    let server = TcpServerSocket(bindAt: PORT)
    server.bind()
    println("carmax-server listening on 0.0.0.0:${PORT}")
    while (true) {
        let client = server.accept()
        spawn {
            try {
                serve(client)
            } finally {
                client.close()
            }
        }
    }
}

func serve(client: TcpSocket): Unit {
    let buffer = Array<Byte>(8192, repeat: 0)
    let count = client.read(buffer)
    if (count <= 0) {
        return
    }
    let request = String.fromUtf8(buffer[0..count])
    client.write(handle(request).toArray())
}
