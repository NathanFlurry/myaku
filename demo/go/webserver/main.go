// The same web server in Go: one goroutine per connection, every request waits for a "database".
package main

import (
	"bytes"
	"net"
	"os"
	"strconv"
	"time"
)

func handle(conn net.Conn, database time.Duration) {
	defer conn.Close()
	buf := make([]byte, 4096)
	for {
		n := 0
		for !bytes.HasSuffix(buf[:n], []byte("\r\n\r\n")) {
			k, err := conn.Read(buf[n:])
			if err != nil {
				return
			}
			n += k
		}
		if database > 0 {
			time.Sleep(database)
		}
		if _, err := conn.Write([]byte("HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nhello\n")); err != nil {
			return
		}
	}
}

func main() {
	database := 50
	if len(os.Args) > 2 {
		database, _ = strconv.Atoi(os.Args[2])
	}
	l, err := net.Listen("tcp", "127.0.0.1:"+os.Args[1])
	if err != nil {
		panic(err)
	}
	for {
		conn, err := l.Accept()
		if err != nil {
			return
		}
		go handle(conn, time.Duration(database)*time.Millisecond)
	}
}
