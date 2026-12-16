// Exercise the actual SDL launch broker without a VM or a running compositor.
#include "sdl_rail_launch.hpp"
#include "sdl_rail_state.hpp"
#include <cassert>
#include <filesystem>
#include <sys/wait.h>

static const char* program = R"(C:\Program Files\Office\WINWORD.EXE)";
static const char* arguments = R"("\\tsclient\home\space, café.docx")";
static int calls = 0;

static UINT execute(RailClientContext*, const RAIL_EXEC_ORDER* order)
{
	assert(std::string(order->RemoteApplicationProgram) == program);
	assert(std::string(order->RemoteApplicationArguments) == arguments);
	assert(std::string(order->RemoteApplicationWorkingDir) == R"(C:\Office)");
	++calls;
	return CHANNEL_RC_OK;
}

int main()
{
	alarm(15);
	SdlRailStateEcho echo;
	echo.syncedThrough(123);
	echo.syncedThrough(100);
	assert(echo.contains(123) && !echo.contains(124) && !echo.contains(0));

	char runtime[] = "/tmp/winapps-rail-XXXXXX";
	assert(mkdtemp(runtime));
	setenv("XDG_RUNTIME_DIR", runtime, 1);
	setenv("WINAPPS_SESSION_REUSE", "1", 1);
	auto* settings = freerdp_settings_new(0);
	assert(settings);
	freerdp_settings_set_string(settings, FreeRDP_ServerHostname, "test.invalid");
	freerdp_settings_set_string(settings, FreeRDP_Username, "user");
	freerdp_settings_set_string(settings, FreeRDP_RemoteApplicationProgram, program);
	freerdp_settings_set_string(settings, FreeRDP_RemoteApplicationCmdLine, arguments);
	freerdp_settings_set_string(settings, FreeRDP_RemoteApplicationWorkingDir, R"(C:\Office)");

	// Full desktops never create or join the RemoteApp socket.
	{ SdlRailLaunch desktop; assert(desktop.prepare(settings) == 0); }
	assert(std::filesystem::is_empty(runtime));
	freerdp_settings_set_bool(settings, FreeRDP_RemoteApplicationMode, TRUE);
	{
		SdlRailLaunch owner;
		assert(owner.prepare(settings) == 0);
		RailClientContext rail{};
		rail.ClientExecute = execute;
		std::array<pid_t, 3> children{};
		for (auto& child : children)
		{
			child = fork();
			assert(child >= 0);
			if (!child)
			{
				SdlRailLaunch requester;
				_exit(requester.prepare(settings) == 1 ? 0 : 1);
			}
		}
		while (calls < 3)
		{
			owner.pollLaunch(&rail);
			usleep(10000);
		}
		for (auto child : children)
		{
			int status = 0;
			assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
		}
		freerdp_settings_set_string(settings, FreeRDP_Username, "other");
		SdlRailLaunch separate;
		assert(separate.prepare(settings) == 0);
	}
	// A client killed before cleanup leaves a socket, but no live owner.
	pid_t child = fork();
	assert(child >= 0);
	if (!child)
	{
		SdlRailLaunch abandoned;
		_exit(abandoned.prepare(settings) == 0 ? 0 : 1);
	}
	int status = 0;
	assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
	{ SdlRailLaunch replacement; assert(replacement.prepare(settings) == 0); }
	assert(chmod(runtime, 0755) == 0);
	{ SdlRailLaunch unsafe; assert(unsafe.prepare(settings) == -1); }
	freerdp_settings_free(settings);
	std::filesystem::remove_all(runtime);
}
