#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <portaudio.h>

#define SERVER_IP "127.0.0.1"   // change to receiver’s IP
#define PORT 5000
#define SAMPLE_RATE 16000
#define FRAMES_PER_BUFFER 256

int main() {
    struct sockaddr_in server_addr;
    int sockfd;
    char buffer[FRAMES_PER_BUFFER * sizeof(short)];

    // UDP socket
    sockfd = socket(AF_INET, SOCK_DGRAM, 0);
    if (sockfd < 0) { perror("socket"); exit(1); }

    memset(&server_addr, 0, sizeof(server_addr));
    server_addr.sin_family = AF_INET;
    server_addr.sin_port = htons(PORT);
    inet_pton(AF_INET, SERVER_IP, &server_addr.sin_addr);

    // Init PortAudio
    Pa_Initialize();
    PaStream *stream;
    Pa_OpenDefaultStream(&stream, 1, 0, paInt16, SAMPLE_RATE,
                         FRAMES_PER_BUFFER, NULL, NULL);
    Pa_StartStream(stream);

    printf("Sending audio to %s:%d...\n", SERVER_IP, PORT);

    while (1) {
        Pa_ReadStream(stream, buffer, FRAMES_PER_BUFFER);
        sendto(sockfd, buffer, sizeof(buffer), 0,
               (struct sockaddr*)&server_addr, sizeof(server_addr));
    }

    Pa_StopStream(stream);
    Pa_CloseStream(stream);
    Pa_Terminate();
    close(sockfd);
    return 0;
}
