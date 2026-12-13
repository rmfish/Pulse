const music = Application("Music");
function read(playlist) {
    return playlist.tracks().map(track => ({
        id: track.persistentID(),
        title: track.name(),
        artist: track.artist(),
        album: track.album(),
        albumArtist: track.albumArtist(),
        duration: track.duration(),
        track: track.trackNumber(),
        disc: track.discNumber()
    }));
}
JSON.stringify({
    library: read(music.libraryPlaylists[0]),
    playlists: music.userPlaylists().filter(p => p.specialKind() === "none")
        .map(p => ({name: p.name(), tracks: read(p)}))
});
