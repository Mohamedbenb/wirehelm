package com.nodecockpit.customization;

import org.junit.Test;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.List;

import static com.nodecockpit.customization.PhotosMediaFolders.TransferProblem.*;
import static org.junit.Assert.*;

public class PhotosOriginalTransferTest {
    @Test public void copiesAnOriginalOfTheExpectedSize() throws IOException {
        byte[] original = {1, 2, 3};
        var target = new ByteArrayOutputStream();
        PhotosMediaFolders.copyOriginal(new ByteArrayInputStream(original), target, 3, () -> {});
        assertArrayEquals(original, target.toByteArray());
    }

    @Test public void rejectsBothShortAndOversizedOriginals() {
        for (int expectedSize : new int[]{1, 3}) {
            var source = new ByteArrayInputStream(new byte[]{1, 2});
            var target = new ByteArrayOutputStream();
            assertEquals(SIZE_MISMATCH, problem(source, target, expectedSize));
        }
    }

    @Test public void verifiesAgainstTheActualOriginalLengthWhenTheProviderKnowsIt() throws IOException {
        byte[] original = new byte[207178];
        var target = new ByteArrayOutputStream();
        long expected = PhotosMediaFolders.originalLength(original.length, 239385);
        PhotosMediaFolders.copyOriginal(new ByteArrayInputStream(original), target, expected, () -> {});
        assertEquals(original.length, target.size());
        assertEquals(239385, PhotosMediaFolders.originalLength(-1, 239385));
        assertEquals(SIZE_MISMATCH, problem(new ByteArrayInputStream(new byte[original.length - 1]),
                new ByteArrayOutputStream(), original.length));
    }

    @Test public void reusesAnExistingFolderByPathOrOffersMatchingNames() {
        var folder = new PhotosMediaFolders.Folder("external_primary", "Pictures/Screenshots/", null, null);
        var alternate = new PhotosMediaFolders.Folder("card", "DCIM/Screenshots/", null, null);
        var exact = PhotosMediaFolders.create("screenshots", false, false);
        var suggested = PhotosMediaFolders.create("Screenshots", false, true);
        assertEquals(List.of(folder), PhotosMediaFolders.matchingExisting(exact, List.of(alternate, folder)));
        assertEquals(List.of(folder), PhotosMediaFolders.matchingExisting(suggested, List.of(folder)));
        assertEquals(List.of(alternate, folder),
                PhotosMediaFolders.matchingExisting(suggested, List.of(alternate, folder)));
        assertEquals(List.of(), PhotosMediaFolders.matchingExisting(suggested, List.of()));
    }

    @Test public void distinguishesFailureReadingPhotosFromFailureWritingTheDestination() {
        var offlineSource = new InputStream() {
            @Override public int read() throws IOException { throw new IOException("Source offline"); }
        };
        var fullDestination = new OutputStream() {
            @Override public void write(int value) throws IOException { throw new IOException("Disk full"); }
        };
        assertEquals(SOURCE_UNAVAILABLE, problem(offlineSource, new ByteArrayOutputStream(), 1));
        assertEquals(DESTINATION, problem(new ByteArrayInputStream(new byte[]{1}), fullDestination, 1));
    }

    @Test public void recognizesOnlyExactOrAndroidNumberedDownloadNames() {
        assertTrue(PhotosMediaFolders.matchesDownloadName("image.png", "image.png"));
        assertTrue(PhotosMediaFolders.matchesDownloadName("image.png", "image (12).png"));
        assertFalse(PhotosMediaFolders.matchesDownloadName("image.png", "image (edit).png"));
        assertFalse(PhotosMediaFolders.matchesDownloadName("image.png", "image (1).jpg"));
        assertFalse(PhotosMediaFolders.matchesDownloadName("image.png", "image ().png"));
    }

    @Test public void checksContentAndLengthBeforeReusingAnOlderLocalDownload() throws IOException {
        byte[] original = {1, 2, 3};
        assertTrue(same(original, original, 3));
        assertFalse(same(original, new byte[]{1, 2, 4}, 3));
        assertFalse(same(original, new byte[]{1, 2}, 3));
        assertFalse(same(original, new byte[]{1, 2, 3, 4}, 3));
        assertFalse(same(new byte[]{1, 2, 3, 4}, original, 3));
    }

    private static boolean same(byte[] original, byte[] existing, long size) throws IOException {
        return PhotosMediaFolders.sameBytes(new ByteArrayInputStream(original),
                new ByteArrayInputStream(existing), size, () -> {});
    }

    private static PhotosMediaFolders.TransferProblem problem(InputStream source, OutputStream target, int size) {
        return assertThrows(PhotosMediaFolders.TransferFailure.class,
                () -> PhotosMediaFolders.copyOriginal(source, target, size, () -> {})).problem;
    }
}
