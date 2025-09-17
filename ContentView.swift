import SwiftUI
import MultipeerConnectivity

struct ContentView: View {
    @StateObject private var manager = SessionManager()
    
    var body: some View {
        NavigationView {
            VStack {
                List {
                    Section(header: Text("Found Peers")) {
                        ForEach(manager.foundPeers, id: \.self) { peer in
                            HStack {
                                Text(peer.displayName)
                                Spacer()
                                Button("Invite") {
                                    manager.invitePeer(peer)
                                }.buttonStyle(BorderlessButtonStyle())
                            }
                        }
                    }
                    Section(header: Text("Connected Peers")) {
                        ForEach(manager.connectedPeers, id: \.self) { peer in
                            Text(peer.displayName)
                        }
                    }
                }
                .listStyle(InsetGroupedListStyle())
                
                // Big PTT button
                VStack {
                    Text(manager.isTransmitting ? "Transmitting..." : "Hold to Talk")
                        .font(.headline)
                        .padding(.bottom, 6)
                    ZStack {
                        Circle()
                            .frame(width: 120, height: 120)
                            .foregroundColor(manager.isTransmitting ? .red : .blue)
                        Text(manager.isTransmitting ? "TALK" : "PTT")
                            .font(.title)
                            .foregroundColor(.white)
                    }
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            if !manager.isTransmitting {
                                manager.startTransmission()
                            }
                        }
                        .onEnded { _ in
                            if manager.isTransmitting {
                                manager.stopTransmission()
                            }
                        }
                    )
                    .padding(.bottom, 20)
                }
            }
            .navigationTitle("WalkiePeer")
        }
    }
}
