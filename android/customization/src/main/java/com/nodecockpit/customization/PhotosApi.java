package com.nodecockpit.customization;

/** Bindings verified against the corresponding Google Photos APKs. */
record PhotosApi(
        String collectionsFragment, String collectionsModel, String accountService,
        String accountProvider, String viewModel, String modelAccount, String topInset,
        ClassNames classes, String pagerCollection, String pagerQuery) {
    record ClassNames(
            String media, String mediaCollection, String provider, String options,
            String pager, String viewerService, String dedupKey, String dedupCollection,
            String collectionWrapper, String mediaLoader, String wrappedCollection,
            String mediaQuery, String uriProvider, String rendition, String uriResolver,
            String services, String viewerOptions) {}

    private static final PhotosApi PHOTOS_81 = new PhotosApi(
            "xnx", "xsu", "cboe", "bE", "f", "f", "ao",
            new ClassNames("calt", "calu", "zvh", "yvg", "ascp", "asdu", "akff", "ptp",
                    "ywt", "yvx", "ywl", "yuq", "yqj", "yqi", "yqk", "cdht", "asdy"),
            "am", "ai");
    private static final PhotosApi PHOTOS_821 = new PhotosApi(
            "ybp", "ygf", "cczs", "ba", "am", "e", "as",
            new ClassNames("cbxd", "cbxe", "aair", "zht", "asxl", "asyr", "akuc", "qeo",
                    "zjh", "zik", "ziz", "zhd", "zcu", "zct", "zcu", "cety", "asyw"),
            "ao", "ak");

    static PhotosApi forVersion(long version) {
        if (version == 52617560) return PHOTOS_81;
        if (version == 52721964) return PHOTOS_821;
        return null;
    }
}
