package com.nodecockpit.customization;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** Restore the Photos provider's URI grant when Android starts or updates Wirehelm. */
public final class PhotosSourcesAccessReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        String action = intent.getAction();
        if (Intent.ACTION_BOOT_COMPLETED.equals(action) || Intent.ACTION_MY_PACKAGE_REPLACED.equals(action)) {
            PhotosSourcesControl.grantAccess(context);
        }
    }
}
