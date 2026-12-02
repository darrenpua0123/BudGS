/**
 * @file android_main.cpp
 * @brief Android entry point for Mobile 3D Gaussian Splatting
 *
 * This file provides the android_main() entry point required by
 * android_native_app_glue for pure C++ NativeActivity applications.
 */

#include <android/asset_manager.h>
#include <cstdlib>
#include <android/log.h>
#include <android/native_window.h>
#include <android_native_app_glue.h>

#include "core/log.h"
#include "core/timer.h"
#include "core/vfs.h"
#include "msplat/app/application.h"
#include "msplat/app/device_manager.h"
#include "msplat/app/platform_adapter.h"

#include <cmath>
#include <cstring>
#include <fstream>
#include <sys/stat.h>
#include <unordered_map>

#include "3dgs_renderer_app.h"

#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, "MSplat", __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, "MSplat", __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, "MSplat", __VA_ARGS__)

using namespace msplat;

namespace msplat::app
{
class AndroidAdapter;
AndroidAdapter *GetAndroidAdapter();
void            SetAndroidAdapter(AndroidAdapter *adapter);
}        // namespace msplat::app

/**
 * @brief Android platform adapter (inline implementation for simplicity)
 */
class AndroidPlatformAdapter : public app::IPlatformAdapter
{
  public:
	AndroidPlatformAdapter(android_app *androidApp) :
	    m_androidApp(androidApp), m_window(nullptr), m_app(nullptr), m_shouldClose(false), m_pointerCount(0), m_lastPinchDistance(0.0f), m_isPinching(false)
	{}

	~AndroidPlatformAdapter() override
	{
		Shutdown();
	}

	bool Initialize(int width, int height, const char *title) override
	{
		(void) width;
		(void) height;
		(void) title;

		return true;
	}

	void SetWindow(ANativeWindow *window)
	{
		m_window = window;
		if (window)
		{
			LOGI("Window set: %dx%d",
			     ANativeWindow_getWidth(window),
			     ANativeWindow_getHeight(window));
		}
	}

	void Shutdown() override
	{
		m_window      = nullptr;
		m_shouldClose = true;
	}

	bool ShouldClose() override
	{
		return m_shouldClose || (m_androidApp && m_androidApp->destroyRequested);
	}

	void PollEvents() override
	{
		// Events are polled in android_main loop
	}

	app::NativeWindowHandle GetNativeWindowHandle() override
	{
		return app::NativeWindowHandle(
		    app::NativeWindowHandle::Type::AndroidNative,
		    m_window);
	}

	void GetFramebufferSize(int *width, int *height) override
	{
		if (m_window)
		{
			*width  = ANativeWindow_getWidth(m_window);
			*height = ANativeWindow_getHeight(m_window);
		}
		else
		{
			*width  = 0;
			*height = 0;
		}
	}

	void SetEventCallbacks(app::IApplication *app) override
	{
		m_app = app;
	}

	void RequestClose()
	{
		m_shouldClose = true;
	}

	float CalculatePinchDistance(AInputEvent *event)
	{
		if (AMotionEvent_getPointerCount(event) < 2)
			return 0.0f;
		float x0 = AMotionEvent_getX(event, 0);
		float y0 = AMotionEvent_getY(event, 0);
		float x1 = AMotionEvent_getX(event, 1);
		float y1 = AMotionEvent_getY(event, 1);
		float dx = x1 - x0;
		float dy = y1 - y0;
		return sqrtf(dx * dx + dy * dy);
	}

	// Handle touch/key input with multi-touch support
	int32_t HandleInputEvent(AInputEvent *event)
	{
		if (!m_app)
			return 0;

		// Forward input events to ImGui first
		// If ImGui consumed the event, don't process it for camera control
		auto *gsApp = dynamic_cast<GaussianSplatRendererApp *>(m_app);
		if (gsApp && gsApp->HandleImGuiInput(event))
		{
			return 1;
		}

		int32_t eventType = AInputEvent_getType(event);

		if (eventType == AINPUT_EVENT_TYPE_MOTION)
		{
			int32_t action       = AMotionEvent_getAction(event);
			int32_t maskedAction = action & AMOTION_EVENT_ACTION_MASK;
			size_t  pointerCount = AMotionEvent_getPointerCount(event);

			float x = AMotionEvent_getX(event, 0);
			float y = AMotionEvent_getY(event, 0);

			switch (maskedAction)
			{
				case AMOTION_EVENT_ACTION_DOWN:
					// First finger down
					m_pointerCount = 1;
					m_isPinching   = false;
					m_app->OnMouseMove(x, y);
					m_app->OnMouseButton(0, 1, 0);
					break;

				case AMOTION_EVENT_ACTION_POINTER_DOWN:
					// Second+ finger down, start pinch zoom
					m_pointerCount = pointerCount;
					if (pointerCount >= 2)
					{
						m_isPinching        = true;
						m_lastPinchDistance = CalculatePinchDistance(event);
						// Release single-finger drag when starting pinch
						m_app->OnMouseButton(0, 0, 0);
					}
					break;

				case AMOTION_EVENT_ACTION_POINTER_UP:
					// One finger lifted, but others still down
					m_pointerCount = pointerCount - 1;
					if (m_pointerCount == 1)
					{
						// Back to single finger, resume drag
						m_isPinching = false;
						m_app->OnMouseMove(x, y);
						m_app->OnMouseButton(0, 1, 0);
					}
					break;

				case AMOTION_EVENT_ACTION_UP:
					// Last finger up
					m_pointerCount = 0;
					m_isPinching   = false;
					m_app->OnMouseMove(x, y);
					m_app->OnMouseButton(0, 0, 0);
					break;

				case AMOTION_EVENT_ACTION_MOVE:
					if (m_isPinching && pointerCount >= 2)
					{
						// Handle pinch zoom
						float currentDistance = CalculatePinchDistance(event);
						float delta           = currentDistance - m_lastPinchDistance;

						// Convert pinch delta to scroll (positive = zoom in, negative = zoom out)
						// Scale factor to make pinch feel natural
						float scrollAmount = delta * 0.01f;

						if (fabsf(scrollAmount) > 0.001f)
						{
							m_app->OnScroll(0.0, scrollAmount);
						}

						m_lastPinchDistance = currentDistance;
					}
					else if (!m_isPinching && m_pointerCount == 1)
					{
						// Single finger drag for rotation
						m_app->OnMouseMove(x, y);
					}
					break;

				case AMOTION_EVENT_ACTION_CANCEL:
					m_pointerCount = 0;
					m_isPinching   = false;
					m_app->OnMouseButton(0, 0, 0);
					break;

				default:
					break;
			}
			return 1;
		}

		if (eventType == AINPUT_EVENT_TYPE_KEY)
		{
			int32_t keyCode    = AKeyEvent_getKeyCode(event);
			int32_t action     = AKeyEvent_getAction(event);
			int     glfwAction = (action == AKEY_EVENT_ACTION_DOWN) ? 1 : 0;
			m_app->OnKey(keyCode, glfwAction, 0);

			if (keyCode == AKEYCODE_BACK && action == AKEY_EVENT_ACTION_UP)
			{
				m_shouldClose = true;
				return 1;
			}
		}

		return 0;
	}

	ANativeWindow *GetWindow() const
	{
		return m_window;
	}
	app::IApplication *GetApplication() const
	{
		return m_app;
	}

  private:
	android_app       *m_androidApp;
	ANativeWindow     *m_window;
	app::IApplication *m_app;
	bool               m_shouldClose;

	size_t m_pointerCount;
	float  m_lastPinchDistance;
	bool   m_isPinching;
};

static AndroidPlatformAdapter   *g_platformAdapter = nullptr;
static GaussianSplatRendererApp *g_app             = nullptr;
static app::DeviceManager       *g_deviceManager   = nullptr;
static bool                      g_initialized     = false;
static timer::Timer              g_frameTimer;
static std::string               g_internalDataPath;
static AAssetManager            *g_assetManager = nullptr;

// Extracted model paths, maps asset path to internal storage path
static std::unordered_map<std::string, std::string> g_extractedModelPaths;

struct ThesisProfileConfig
{
        std::string model           = "bicycle_rg100.ply";
        std::string scene           = "unknown";
        float       gaussianRatio   = 1.00f;
        float       resolutionRatio = 0.25f;
        float       targetFps       = 0.0f;
        bool        showHud         = false;
        float       cameraPosX      = 0.0f;
        float       cameraPosY      = 0.0f;
        float       cameraPosZ      = 3.0f;
        float       cameraFrontX    = 0.0f;
        float       cameraFrontY    = 0.0f;
        float       cameraFrontZ    = -1.0f;
        float       cameraUpX       = 0.0f;
        float       cameraUpY       = 1.0f;
        float       cameraUpZ       = 0.0f;
        float       cameraFovY      = 45.0f;
};

static bool IsSupportedProfilingResolutionRatio(float ratio)
{
        return ratio == 1.00f || ratio == 0.75f || ratio == 0.50f || ratio == 0.25f;
}

static bool HandleThesisProfileFloat(const std::string &line, const char *key, float &output)
{
        const std::string prefix = std::string(key) + "=";
        if (line.rfind(prefix, 0) != 0)
        {
                return false;
        }

        const std::string value = line.substr(prefix.size());
        char *end = nullptr;
        const float parsed = std::strtof(value.c_str(), &end);

        if (end != value.c_str() && *end == '\0')
        {
                output = parsed;
        }
        else
        {
                LOGE("Invalid thesis profiling %s: %s", key, value.c_str());
        }

        return true;
}

static ThesisProfileConfig LoadThesisProfileConfig()
{
        ThesisProfileConfig config;
        const std::string configPath = g_internalDataPath + "/thesis_profile.cfg";
        std::ifstream file(configPath);

        if (!file.is_open())
        {
                LOGI("Thesis profile config not found; using defaults.");
                return config;
        }

        std::string line;
        while (std::getline(file, line))
        {
                if (!line.empty() && line.back() == '\r')
                {
                        line.pop_back();
                }

                if (
                    HandleThesisProfileFloat(line, "r_G", config.gaussianRatio) ||
                    HandleThesisProfileFloat(line, "target_fps", config.targetFps) ||
                    HandleThesisProfileFloat(line, "camera_px", config.cameraPosX) ||
                    HandleThesisProfileFloat(line, "camera_py", config.cameraPosY) ||
                    HandleThesisProfileFloat(line, "camera_pz", config.cameraPosZ) ||
                    HandleThesisProfileFloat(line, "camera_front_x", config.cameraFrontX) ||
                    HandleThesisProfileFloat(line, "camera_front_y", config.cameraFrontY) ||
                    HandleThesisProfileFloat(line, "camera_front_z", config.cameraFrontZ) ||
                    HandleThesisProfileFloat(line, "camera_up_x", config.cameraUpX) ||
                    HandleThesisProfileFloat(line, "camera_up_y", config.cameraUpY) ||
                    HandleThesisProfileFloat(line, "camera_up_z", config.cameraUpZ) ||
                    HandleThesisProfileFloat(line, "camera_fov_y", config.cameraFovY))
                {
                        continue;
                }

                if (line.rfind("model=", 0) == 0)
                {
                        const std::string model = line.substr(6);
                        if (!model.empty() &&
                            model.find('/') == std::string::npos &&
                            model.find('\\') == std::string::npos)
                        {
                                config.model = model;
                        }
                }
                else if (line.rfind("scene=", 0) == 0)
                {
                        const std::string scene = line.substr(6);
                        if (!scene.empty())
                        {
                                config.scene = scene;
                        }
                }
                else if (line.rfind("show_hud=", 0) == 0)
                {
                        const std::string value = line.substr(9);
                        config.showHud = (value == "1" || value == "true" || value == "True");
                }
                else if (line.rfind("r_R=", 0) == 0)
                {
                        const std::string value = line.substr(4);
                        char *end = nullptr;
                        const float ratio = std::strtof(value.c_str(), &end);

                        if (end != value.c_str() &&
                            *end == '\0' &&
                            IsSupportedProfilingResolutionRatio(ratio))
                        {
                                config.resolutionRatio = ratio;
                        }
                        else
                        {
                                LOGE("Invalid thesis profiling r_R: %s", value.c_str());
                        }
                }
        }

        return config;
}

static bool FileExists(const char *path)
{
	struct stat buffer;
	return (stat(path, &buffer) == 0);
}

/**
 * @brief Extract an asset file to internal storage
 * @param assetManager Android asset manager
 * @param assetPath Path within assets (e.g., "models/flowers_1.ply")
 * @param outputPath Full path to write the extracted file
 * @return true if extraction succeeded
 */
static bool ExtractAssetToFile(AAssetManager *assetManager, const char *assetPath, const char *outputPath)
{
	AAsset *asset = AAssetManager_open(assetManager, assetPath, AASSET_MODE_STREAMING);
	if (!asset)
	{
		LOGE("Failed to open asset: %s", assetPath);
		return false;
	}

	off_t assetSize = AAsset_getLength(asset);
	LOGI("Extracting asset %s (%ld bytes) to %s", assetPath, (long) assetSize, outputPath);

	std::ofstream outFile(outputPath, std::ios::binary);
	if (!outFile.is_open())
	{
		LOGE("Failed to create output file: %s", outputPath);
		AAsset_close(asset);
		return false;
	}

	const size_t      bufferSize = 64 * 1024;
	std::vector<char> buffer(bufferSize);
	int               bytesRead;
	size_t            totalRead = 0;

	while ((bytesRead = AAsset_read(asset, buffer.data(), bufferSize)) > 0)
	{
		outFile.write(buffer.data(), bytesRead);
		totalRead += bytesRead;
	}

	outFile.close();
	AAsset_close(asset);

	LOGI("Extracted %zu bytes to %s", totalRead, outputPath);
	return totalRead == static_cast<size_t>(assetSize);
}

/**
 * @brief Get the extracted filesystem path for an asset, extracting if needed
 * @param assetManager Android asset manager
 * @param assetPath Path within assets (e.g., "models/flowers_1.ply")
 * @return Filesystem path to extracted file, or empty string on failure
 */
static std::string GetExtractedModelPath(AAssetManager *assetManager, const char *assetPath)
{
	auto it = g_extractedModelPaths.find(assetPath);
	if (it != g_extractedModelPaths.end())
	{
		return it->second;
	}

	// Extract filename from asset path (e.g., "models/flowers_1.ply" -> "flowers_1.ply")
	const char *filename = strrchr(assetPath, '/');
	filename             = filename ? filename + 1 : assetPath;

	std::string outputPath = g_internalDataPath + "/" + filename;

	if (!FileExists(outputPath.c_str()))
	{
		if (!ExtractAssetToFile(assetManager, assetPath, outputPath.c_str()))
		{
			LOGE("Failed to extract asset: %s", assetPath);
			return "";
		}
	}

	g_extractedModelPaths[assetPath] = outputPath;
	return outputPath;
}

// Public function for app to resolve asset paths to filesystem paths
extern "C" const char *Android_ResolveAssetPath(const char *assetPath)
{
	static std::string lastResolvedPath;

	if (!g_assetManager || !assetPath)
	{
		return nullptr;
	}

	lastResolvedPath = GetExtractedModelPath(g_assetManager, assetPath);
	return lastResolvedPath.empty() ? nullptr : lastResolvedPath.c_str();
}

/**
 * @brief Handle Android app commands
 */
static void HandleAppCmd(android_app *androidApp, int32_t cmd)
{
	switch (cmd)
	{
		case APP_CMD_INIT_WINDOW:
			LOGI("APP_CMD_INIT_WINDOW");
			if (androidApp->window != nullptr && !g_initialized)
			{
				// Store internal data path and asset manager for file extraction
				g_internalDataPath = androidApp->activity->internalDataPath;
				g_assetManager     = androidApp->activity->assetManager;
				LOGI("Internal data path: %s", g_internalDataPath.c_str());

				g_platformAdapter = new AndroidPlatformAdapter(androidApp);
				g_platformAdapter->SetWindow(androidApp->window);

				g_app = new GaussianSplatRendererApp();
				g_app->SetImGuiWindow(androidApp->window);
				// Thesis profiling: hide overlay without changing Android pre-rotation behavior.
				g_app->SetImGuiVisible(false);
				// Thesis profiling: persist raw timing trace in app-private storage.
				std::string tracePath = g_internalDataPath + "/thesis_trace.csv";
				g_app->SetThesisTracePath(tracePath.c_str());
                                // Thesis profiling configuration: resolve before renderer initialization.
                                ThesisProfileConfig profileConfig = LoadThesisProfileConfig();
                                g_app->SetProfilingResolutionRatio(profileConfig.resolutionRatio);
                                g_app->SetBudgsHudConfig(
                                    profileConfig.scene.c_str(),
                                    profileConfig.gaussianRatio,
                                    profileConfig.targetFps,
                                    profileConfig.showHud);
                                g_app->SetProfilingCamera(
                                    msplat::math::vec3(profileConfig.cameraPosX, profileConfig.cameraPosY, profileConfig.cameraPosZ),
                                    msplat::math::vec3(profileConfig.cameraFrontX, profileConfig.cameraFrontY, profileConfig.cameraFrontZ),
                                    msplat::math::vec3(profileConfig.cameraUpX, profileConfig.cameraUpY, profileConfig.cameraUpZ),
                                    profileConfig.cameraFovY);

                                LOGI("THESIS_CAMERA pos=(%.4f,%.4f,%.4f) front=(%.4f,%.4f,%.4f) up=(%.4f,%.4f,%.4f) fov_y=%.4f",
                                     profileConfig.cameraPosX, profileConfig.cameraPosY, profileConfig.cameraPosZ,
                                     profileConfig.cameraFrontX, profileConfig.cameraFrontY, profileConfig.cameraFrontZ,
                                     profileConfig.cameraUpX, profileConfig.cameraUpY, profileConfig.cameraUpZ,
                                     profileConfig.cameraFovY);

                                std::string assetPath = "models/" + profileConfig.model;
                                std::string plyPath = GetExtractedModelPath(g_assetManager, assetPath.c_str());

                                LOGI("THESIS_PROFILE_CONFIG model=%s scene=%s r_G=%.2f r_R=%.2f target_fps=%.1f show_hud=%d",
                                     profileConfig.model.c_str(),
                                     profileConfig.scene.c_str(),
                                     profileConfig.gaussianRatio,
                                     profileConfig.resolutionRatio,
                                     profileConfig.targetFps,
                                     profileConfig.showHud ? 1 : 0);

                                if (!plyPath.empty())
                                {
                                        LOGI("Profiling startup model: %s", plyPath.c_str());
                                        g_app->SetSplatPath(plyPath.c_str());
                                }
                                else
                                {
                                        LOGE("Failed to resolve profiling model: %s", assetPath.c_str());
                                }

				g_deviceManager = new app::DeviceManager(g_app);

				// Create Android asset VFS for shader loading
				auto assetVfs = container::make_shared<vfs::AndroidAssetFileSystem>(g_assetManager);
				auto rootVfs  = container::make_shared<vfs::RootFileSystem>();
				rootVfs->mount("/", assetVfs);
				g_deviceManager->SetVFS(rootVfs);
				LOGI("Android VFS initialized with asset manager");

				// Initialize with our adapter
				if (g_deviceManager->InitWithAdapter(g_platformAdapter))
				{
					g_initialized = true;
					g_frameTimer.start();
					LOGI("Application initialized successfully");
				}
				else
				{
					LOGE("Failed to initialize application");
					delete g_deviceManager;
					delete g_app;
					delete g_platformAdapter;
					g_deviceManager   = nullptr;
					g_app             = nullptr;
					g_platformAdapter = nullptr;
				}
			}
			break;

		case APP_CMD_TERM_WINDOW:
			LOGI("APP_CMD_TERM_WINDOW");
			if (g_initialized)
			{
				g_deviceManager->Shutdown();
				delete g_deviceManager;
				delete g_app;
				delete g_platformAdapter;
				g_deviceManager   = nullptr;
				g_app             = nullptr;
				g_platformAdapter = nullptr;
				g_initialized     = false;
			}
			break;

		case APP_CMD_WINDOW_RESIZED:
			LOGI("APP_CMD_WINDOW_RESIZED");
			if (g_initialized && g_deviceManager && androidApp->window)
			{
				int width  = ANativeWindow_getWidth(androidApp->window);
				int height = ANativeWindow_getHeight(androidApp->window);
				g_deviceManager->HandleResize(width, height);
			}
			break;

		case APP_CMD_GAINED_FOCUS:
			LOGI("APP_CMD_GAINED_FOCUS");
			break;

		case APP_CMD_LOST_FOCUS:
			LOGI("APP_CMD_LOST_FOCUS");
			break;

		case APP_CMD_PAUSE:
			LOGI("APP_CMD_PAUSE");
			break;

		case APP_CMD_RESUME:
			LOGI("APP_CMD_RESUME");
			break;

		case APP_CMD_SAVE_STATE:
			LOGI("APP_CMD_SAVE_STATE");
			break;

		case APP_CMD_DESTROY:
			LOGI("APP_CMD_DESTROY");
			break;
	}
}

/**
 * @brief Handle input events
 */
static int32_t HandleInputEvent(android_app *androidApp, AInputEvent *event)
{
	(void) androidApp;
	if (g_platformAdapter)
	{
		return g_platformAdapter->HandleInputEvent(event);
	}
	return 0;
}

/**
 * @brief Android main entry point for NativeActivity applications
 */
void android_main(struct android_app *androidApp)
{
	LOGI("android_main started");

	androidApp->onAppCmd     = HandleAppCmd;
	androidApp->onInputEvent = HandleInputEvent;

	// Main loop
	while (true)
	{
		int                         events;
		struct android_poll_source *source;

		// Poll events. Block if not initialized (waiting for window).
		while (ALooper_pollOnce(g_initialized ? 0 : -1, nullptr, &events, (void **) &source) >= 0)
		{
			if (source != nullptr)
			{
				source->process(androidApp, source);
			}

			if (androidApp->destroyRequested != 0)
			{
				LOGI("Destroy requested, exiting");
				if (g_initialized)
				{
					g_deviceManager->Shutdown();
					delete g_deviceManager;
					delete g_app;
					delete g_platformAdapter;
					g_deviceManager   = nullptr;
					g_app             = nullptr;
					g_platformAdapter = nullptr;
					g_initialized     = false;
				}
				return;
			}
		}

		// Render frame if initialized
		if (g_initialized && g_deviceManager)
		{
			g_frameTimer.stop();
			float deltaTime = static_cast<float>(g_frameTimer.elapsedSeconds());
			g_frameTimer.start();

			g_deviceManager->RenderFrame(deltaTime);
		}
	}
}
