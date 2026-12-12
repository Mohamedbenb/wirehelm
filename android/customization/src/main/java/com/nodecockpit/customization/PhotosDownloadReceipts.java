package com.nodecockpit.customization;

import android.content.ContentValues;
import android.content.Context;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;
import android.net.Uri;

import java.util.HashMap;
import java.util.Map;

/** Keeps the link between a Photos item and the local file Wirehelm verified. */
final class PhotosDownloadReceipts extends SQLiteOpenHelper {
    PhotosDownloadReceipts(Context context) {
        super(context, "wirehelm_photos_receipts.db", null, 1);
    }

    @Override public void onCreate(SQLiteDatabase db) {
        db.execSQL("CREATE TABLE saved (account INTEGER, item TEXT, uri TEXT NOT NULL, PRIMARY KEY(account, item))");
    }

    @Override public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) {}

    Map<String, Uri> forAccount(int account) {
        Map<String, Uri> saved = new HashMap<>();
        try (var rows = getReadableDatabase().query("saved", new String[]{"item", "uri"},
                "account=?", new String[]{Integer.toString(account)}, null, null, null)) {
            while (rows.moveToNext()) saved.put(rows.getString(0), Uri.parse(rows.getString(1)));
        }
        return saved;
    }

    Uri find(int account, String item) {
        try (var row = getReadableDatabase().query("saved", new String[]{"uri"}, "account=? AND item=?",
                new String[]{Integer.toString(account), item}, null, null, null)) {
            return row.moveToFirst() ? Uri.parse(row.getString(0)) : null;
        }
    }

    void record(int account, String item, Uri uri) {
        ContentValues values = new ContentValues();
        values.put("account", account);
        values.put("item", item);
        values.put("uri", uri.toString());
        getWritableDatabase().replaceOrThrow("saved", null, values);
    }
}
