#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <portaudio.h>

#define PORT 5000
#define SAMPLE_RATE 16000
#define FRAMES_PER_BUFFER 256

int main() {
    struct sockaddr_in server_addr, client_addr;
    socklen_t addr_len = sizeof(client_addr);
    char buffer[FRAMES_PER_BUFFER * sizeof(short)];

    // UDP socket
    int sockfd = socket(AF_INET, SOCK_DGRAM, 0);
    if (sockfd < 0) { perror("socket"); exit(1); }

    memset(&server_addr, 0, sizeof(server_addr));
    server_addr.sin_family = AF_INET;
    server_addr.sin_port = htons(PORT);
    server_addr.sin_addr.s_addr = INADDR_ANY;

    if (bind(sockfd, (struct sockaddr*)&server_addr, sizeof(server_addr)) < 0) {
        perror("bind"); exit(1);
    }

    // Init PortAudio
    Pa_Initialize();
    PaStream *stream;
    Pa_OpenDefaultStream(&stream, 0, 1, paInt16, SAMPLE_RATE,
                         FRAMES_PER_BUFFER, NULL, NULL);
    Pa_StartStream(stream);

    printf("Listening on port %d...\n", PORT);

    while (1) {
        int bytes = recvfrom(sockfd, buffer, sizeof(buffer), 0,
                             (struct sockaddr*)&client_addr, &addr_len);
        if (bytes > 0) {
            Pa_WriteStream(stream, buffer, FRAMES_PER_BUFFER);
        }
    }

    Pa_StopStream(stream);
    Pa_CloseStream(stream);
    Pa_Terminate();
    close(sockfd);
    return 0;
}
