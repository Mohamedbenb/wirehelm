package com.nodecockpit.customization;

import android.content.ContentResolver;
import android.content.ContentUris;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.provider.MediaStore;
import android.provider.MediaStore.MediaColumns;

import java.io.DataInputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

final class PhotosMediaFolders {
    record Folder(String volume, String path, Uri image, Uri video) {
        String label() {
            String trimmed = path.substring(0, path.length() - 1);
            return trimmed.substring(trimmed.lastIndexOf('/') + 1);
        }

        String detail() {
            return volume.equals(MediaStore.VOLUME_EXTERNAL_PRIMARY) ? path : volume + " / " + path;
        }
    }

    private record Location(String volume, String path) {}

    static List<Folder> existing(ContentResolver resolver, CancellationSignal signal) {
        Map<Location, Uri> images = new HashMap<>();
        Map<Location, Uri> videos = new HashMap<>();
        collect(resolver, false, images, signal);
        collect(resolver, true, videos, signal);
        List<Folder> folders = new ArrayList<>();
        images.forEach((location, uri) -> folders.add(
                new Folder(location.volume(), location.path(), uri, videos.remove(location))));
        videos.forEach((location, uri) -> folders.add(new Folder(location.volume(), location.path(), null, uri)));
        folders.sort(Comparator.comparing(Folder::label, String.CASE_INSENSITIVE_ORDER).thenComparing(Folder::detail));
        return folders;
    }

    private static void collect(ContentResolver resolver, boolean video, Map<Location, Uri> folders,
                                CancellationSignal signal) {
        Uri collection = collection(MediaStore.VOLUME_EXTERNAL, video);
        try (Cursor rows = resolver.query(collection,
                new String[]{MediaColumns._ID, MediaColumns.VOLUME_NAME, MediaColumns.RELATIVE_PATH},
                null, null, null, signal)) {
            if (rows == null) return;
            while (rows.moveToNext()) {
                signal.throwIfCanceled();
                String volume = rows.getString(1);
                String path = rows.getString(2);
                if (volume == null || path == null || path.isEmpty() || !path.endsWith("/")) continue;
                var location = new Location(volume, path);
                folders.putIfAbsent(location, ContentUris.withAppendedId(collection(volume, video), rows.getLong(0)));
            }
        }
    }

    static Folder create(String name, boolean camera, boolean containsVideo) {
        String cleaned = name.trim();
        if (cleaned.isEmpty() || cleaned.startsWith(".") || cleaned.length() > 100
                || !cleaned.equals(safeName(cleaned))) throw new IllegalArgumentException("Invalid folder name");
        String parent = camera ? "DCIM/" : containsVideo ? "Movies/" : "Pictures/";
        return new Folder(MediaStore.VOLUME_EXTERNAL_PRIMARY, parent + cleaned + "/", null, null);
    }

    static List<Folder> matchingExisting(Folder requested, List<Folder> existing) {
        var exact = existing.stream().filter(folder -> folder.volume().equals(requested.volume())
                && folder.path().equalsIgnoreCase(requested.path())).findFirst();
        if (exact.isPresent()) return List.of(exact.get());
        return existing.stream().filter(folder -> folder.label().equalsIgnoreCase(requested.label())).toList();
    }

    static String safeName(String name) {
        return name.replaceAll("[/\\\\:*?\"<>|\\p{Cc}\\p{Cf}]", "_");
    }

    static Uri reserve(ContentResolver resolver, Folder folder, CloudCameraIndex.Download item) throws IOException {
        boolean video = item.mime().startsWith("video/");
        Uri collection = collection(folder.volume(), video);
        ContentValues values = new ContentValues();
        values.put(MediaColumns.DISPLAY_NAME, safeName(item.name()));
        values.put(MediaColumns.MIME_TYPE, item.mime());
        values.put(MediaColumns.RELATIVE_PATH, folder.path());
        values.put(MediaColumns.DATE_TAKEN, item.dateTaken());
        values.put(MediaColumns.IS_PENDING, 1);
        Bundle options = new Bundle();
        Uri related = video ? folder.video() : folder.image();
        if (related != null) options.putParcelable(MediaStore.QUERY_ARG_RELATED_URI, related);
        Uri result = resolver.insert(collection, values, options);
        if (result == null) throw new IOException("Android rejected the destination");
        return result;
    }

    static Uri findPreviousCopy(Context context, Folder folder, CloudCameraIndex.Download item,
                                Uri original, CancellationSignal signal) {
        var resolver = context.getContentResolver();
        Uri destination = collection(folder.volume(), item.mime().startsWith("video/"));
        String filename = safeName(item.name());
        try (Cursor rows = resolver.query(destination,
                new String[]{MediaColumns._ID, MediaColumns.DISPLAY_NAME, MediaColumns.SIZE},
                MediaColumns.RELATIVE_PATH + "=? AND " + MediaColumns.DATE_TAKEN + "=? AND "
                        + MediaColumns.OWNER_PACKAGE_NAME + "=? AND " + MediaColumns.IS_PENDING + "=0",
                new String[]{folder.path(), Long.toString(item.dateTaken()), context.getPackageName()},
                null, signal)) {
            if (rows == null) return null;
            while (rows.moveToNext()) {
                signal.throwIfCanceled();
                long size = rows.getLong(2);
                if (size <= 0 || !matchesDownloadName(filename, rows.getString(1))) continue;
                Uri candidate = ContentUris.withAppendedId(destination, rows.getLong(0));
                if (sameOriginal(resolver, original, candidate, size, signal)) return candidate;
            }
        } catch (IllegalArgumentException | SecurityException unavailable) {
            android.util.Log.w("WirehelmCloudCamera", "Could not check for a previous download");
        }
        return null;
    }

    static boolean matchesDownloadName(String requested, String existing) {
        if (requested.equals(existing)) return true;
        if (existing == null) return false;
        int dot = requested.lastIndexOf('.');
        String base = dot > 0 ? requested.substring(0, dot) : requested;
        String suffix = dot > 0 ? requested.substring(dot) : "";
        String prefix = base + " (";
        String ending = ")" + suffix;
        if (!existing.startsWith(prefix) || !existing.endsWith(ending)
                || existing.length() <= prefix.length() + ending.length()) return false;
        return existing.substring(prefix.length(), existing.length() - ending.length())
                .chars().allMatch(c -> c >= '0' && c <= '9');
    }

    private static boolean sameOriginal(ContentResolver resolver, Uri original, Uri candidate, long size,
                                        CancellationSignal signal) {
        try (var source = resolver.openAssetFileDescriptor(original, "r", signal);
             var existing = resolver.openInputStream(candidate)) {
            if (source == null || existing == null) return false;
            long sourceSize = source.getLength();
            if (sourceSize > 0 && sourceSize != size) return false;
            try (var input = source.createInputStream()) {
                if (!sameBytes(input, existing, size, signal::throwIfCanceled)) return false;
                var descriptor = source.getParcelFileDescriptor();
                if (descriptor.canDetectErrors()) descriptor.checkError();
                return true;
            }
        } catch (IOException unavailable) {
            return false;
        }
    }

    static boolean sameBytes(InputStream source, InputStream existing, long size, Runnable checkCanceled)
            throws IOException {
        if (size <= 0) return false;
        var left = new DataInputStream(source);
        var right = new DataInputStream(existing);
        byte[] first = new byte[32 * 1024];
        byte[] second = new byte[first.length];
        try {
            while (size > 0) {
                checkCanceled.run();
                int chunk = (int) Math.min(size, first.length);
                left.readFully(first, 0, chunk);
                right.readFully(second, 0, chunk);
                for (int i = 0; i < chunk; i++) {
                    if (first[i] != second[i]) return false;
                }
                size -= chunk;
            }
            checkCanceled.run();
            return left.read() == -1 && right.read() == -1;
        } catch (EOFException truncated) {
            return false;
        }
    }

    static void transfer(ContentResolver resolver, Uri original, Uri target, long expectedBytes,
                         CancellationSignal signal) throws IOException {
        try (var source = resolver.openAssetFileDescriptor(original, "r", signal)) {
            if (source == null) throw new TransferFailure(TransferProblem.SOURCE_UNAVAILABLE, null);
            long length = originalLength(source.getLength(), expectedBytes);
            if (length != expectedBytes) {
                android.util.Log.i("WirehelmCloudCamera", "Using original descriptor size instead of the cached size");
            }
            try (InputStream input = source.createInputStream()) {
                try (OutputStream output = resolver.openOutputStream(target, "wt")) {
                    if (output == null) throw new TransferFailure(TransferProblem.DESTINATION, null);
                    copyOriginal(input, output, length, signal::throwIfCanceled);
                } catch (TransferFailure error) {
                    throw error;
                } catch (IOException error) {
                    throw new TransferFailure(TransferProblem.DESTINATION, error);
                }
                var descriptor = source.getParcelFileDescriptor();
                if (descriptor.canDetectErrors()) descriptor.checkError();
            }
        } catch (TransferFailure error) {
            throw error;
        } catch (IOException error) {
            throw new TransferFailure(TransferProblem.SOURCE_UNAVAILABLE, error);
        }
    }

    static long originalLength(long providerBytes, long indexedBytes) {
        return providerBytes > 0 ? providerBytes : indexedBytes;
    }

    static void copyOriginal(InputStream input, OutputStream output, long expectedBytes, Runnable checkCanceled)
            throws IOException {
        long count = 0;
        byte[] buffer = new byte[128 * 1024];
        while (true) {
            checkCanceled.run();
            int read;
            try {
                read = input.read(buffer);
            } catch (IOException error) {
                throw new TransferFailure(TransferProblem.SOURCE_UNAVAILABLE, error);
            }
            if (read < 0) break;
            count += read;
            if (count > expectedBytes) throw new TransferFailure(TransferProblem.SIZE_MISMATCH, null);
            try {
                output.write(buffer, 0, read);
            } catch (IOException error) {
                throw new TransferFailure(TransferProblem.DESTINATION, error);
            }
        }
        if (count != expectedBytes) throw new TransferFailure(TransferProblem.SIZE_MISMATCH, null);
    }

    enum TransferProblem { SOURCE_UNAVAILABLE, SIZE_MISMATCH, DESTINATION }

    static final class TransferFailure extends IOException {
        final TransferProblem problem;

        TransferFailure(TransferProblem problem, IOException cause) {
            super(problem.name(), cause);
            this.problem = problem;
        }
    }

    static void publish(ContentResolver resolver, Uri target, long dateTaken) throws IOException {
        ContentValues values = new ContentValues();
        values.put(MediaColumns.DATE_TAKEN, dateTaken);
        values.put(MediaColumns.IS_PENDING, 0);
        if (resolver.update(target, values, null, null) != 1) {
            throw new IOException("Could not publish the finished download");
        }
    }

    /** Returns 1 for a pending row, 0 for a published row, and -1 if it no longer exists. */
    static int pendingState(ContentResolver resolver, Uri target) {
        Bundle options = new Bundle();
        options.putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE);
        try (Cursor row = resolver.query(target, new String[]{MediaColumns.IS_PENDING}, options, null)) {
            return row != null && row.moveToFirst() ? row.getInt(0) : -1;
        }
    }

    private static Uri collection(String volume, boolean video) {
        return video ? MediaStore.Video.Media.getContentUri(volume) : MediaStore.Images.Media.getContentUri(volume);
    }
}
