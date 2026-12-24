/*
 * onu_cli — minimal CLI interface to /dev/onu0
 * Sends a text command via the FIO_ONU_CLI ioctl and prints the response.
 * Usage: onu_cli <command> [args...]
 */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <stdint.h>

struct fio_exchange {
	int error;
	uint32_t length;
	void *p_data;
} __attribute__((packed));

/* _IO(1, 255) for MIPS: _IOC_NONE=1 on MIPS */
#define ONU_MAGIC 1
#define FIO_ONU_CLI _IO(ONU_MAGIC, 255)

int main(int argc, char **argv)
{
	char buf[4096];
	struct fio_exchange ex;
	int fd, i, off = 0;

	if (argc < 2) {
		fprintf(stderr, "usage: onu_cli <command> [args...]\n");
		return 1;
	}

	for (i = 1; i < argc; i++) {
		if (i > 1)
			buf[off++] = ' ';
		int n = snprintf(buf + off, sizeof(buf) - off, "%s", argv[i]);
		if (n < 0 || off + n >= (int)sizeof(buf) - 1)
			break;
		off += n;
	}
	buf[off] = '\0';

	fd = open("/dev/onu0", O_RDWR);
	if (fd < 0) {
		perror("/dev/onu0");
		return 1;
	}

	ex.error = 0;
	ex.length = off;
	ex.p_data = buf;

	if (ioctl(fd, FIO_ONU_CLI, &ex) < 0) {
		perror("ioctl");
		close(fd);
		return 1;
	}

	if (ex.length > 0 && ex.length < sizeof(buf)) {
		buf[ex.length] = '\0';
		printf("%s\n", buf);
	}

	close(fd);
	return ex.error ? 1 : 0;
}
