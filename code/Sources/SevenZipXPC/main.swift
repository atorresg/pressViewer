import Foundation

let service = SevenZipService()
let listener = NSXPCListener.service()
listener.delegate = service
listener.resume()
