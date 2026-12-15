package dev.z_wgpu_native.panel;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;
import android.graphics.PixelFormat;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.Window;
import android.view.WindowManager;

/**
 * A minimal full-screen shell: one SurfaceView, handed to the native renderer
 * over JNI. The native side owns the render thread; this class only drives the
 * surface lifecycle.
 */
public final class MainActivity extends Activity implements SurfaceHolder.Callback {
    static {
        System.loadLibrary("panel");
    }

    private static native void nativeRender(Surface surface);

    private static native void nativeStop();

    private static final String TAG = "wgpu-panel";

    private SurfaceView surfaceView;
    private Thread renderThread;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        requestWindowFeature(Window.FEATURE_NO_TITLE);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);

        // Hide the navigation bar as well. Otherwise the SurfaceView is inset by
        // its height while the EGL window surface still spans the display, and
        // the final blit leaves a stale band at the top.
        getWindow().getDecorView().setSystemUiVisibility(
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                        | View.SYSTEM_UI_FLAG_FULLSCREEN
                        | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                        | View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                        | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                        | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);

        surfaceView = new SurfaceView(this);
        // Use 32-bit buffers. The default SurfaceView format is RGB_565, which
        // the GLES swapchain conversion path renders with a stale band at the
        // top on old drivers, and 16-bit colour is wrong here.
        surfaceView.getHolder().setFormat(PixelFormat.RGBA_8888);
        surfaceView.getHolder().addCallback(this);
        setContentView(surfaceView);
    }

    @Override
    public void surfaceCreated(SurfaceHolder holder) {
        Log.d(TAG, "surfaceCreated " + holder.getSurface());
        final Surface surface = holder.getSurface();
        renderThread = new Thread(new Runnable() {
            @Override
            public void run() {
                nativeRender(surface);
            }
        }, "wgpu-render");
        renderThread.start();
    }

    @Override
    public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {
        Log.d(TAG, "surfaceChanged " + width + "x" + height);
        // The native loop polls the ANativeWindow size and reconfigures itself.
    }

    @Override
    public void surfaceDestroyed(SurfaceHolder holder) {
        Log.d(TAG, "surfaceDestroyed");
        nativeStop();
        if (renderThread != null) {
            try {
                renderThread.join();
            } catch (InterruptedException ignored) {
                Thread.currentThread().interrupt();
            }
            renderThread = null;
        }
    }
}
