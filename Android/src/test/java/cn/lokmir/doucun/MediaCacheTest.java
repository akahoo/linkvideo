package cn.lokmir.doucun;

import android.net.Uri;
import java.io.*;
import java.nio.file.Files;
import org.json.*;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.annotation.Config;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk=34)
public class MediaCacheTest {
    Store db;MediaCache media;
    long now;
    @Before public void setup(){
        db=new Store(RuntimeEnvironment.getApplication());
        // Robolectric gives each test a new data root. Reattach the manifest provider
        // so AndroidX resolves paths against this sandbox instead of the last test's.
        String authority=db.context.getPackageName()+".movies";
        android.content.pm.ProviderInfo provider=db.context.getPackageManager().resolveContentProvider(
            authority,android.content.pm.PackageManager.GET_META_DATA);
        new androidx.core.content.FileProvider().attachInfo(db.context,provider);
        db.p.edit().clear().commit();
        media=new MediaCache(db);now=System.currentTimeMillis();
        media.sweep(true,true,now);
    }
    File album(String value)throws Exception{
        File source=File.createTempFile("example",".mp4",db.context.getCacheDir());
        Files.write(source.toPath(),value.getBytes("UTF-8"));
        return source;
    }
    @Test public void photoDeletionRemovesOnlyConfirmedExportAndItsBytes()throws Exception{
        class Library extends MediaCache{
            String version="v1";
            Library(Store store){super(store);}
            @Override String libraryVersion(){return version;}
            @Override boolean deletedPhoto(Uri uri){return uri.getLastPathSegment().equals("5");}
        }
        Library library=new Library(db);
        assertTrue(db.on(MediaCache.PHOTO_SYNC));
        File a=media.keep(album("a"),"jpg"), b=media.keep(album("b"),"jpg"),
            movie=media.keep(album("movie"),"mp4"),local=media.keep(album("local"),"jpg");
        JSONObject first=db.record("album","1p",Uri.EMPTY,false,0,a);
        JSONObject next=db.record("album","2p",Uri.EMPTY,false,0,b);
        JSONObject clip=db.record("album","3v",Uri.EMPTY,true,0,movie);
        db.record("album","4p",Uri.EMPTY,false,0,local);
        Uri deleted=Uri.parse("content://media/external/images/media/5");
        library.rememberPhotoExports(java.util.List.of(first,next,clip),java.util.List.of(deleted,
            Uri.parse("content://media/external/images/media/6"),deleted));
        library.version="v2";
        assertFalse(library.syncDeletedPhotos());
        library.version="v1";
        db.p.edit().putBoolean(MediaCache.PHOTO_SYNC,false).apply();
        assertFalse(library.syncDeletedPhotos());
        assertTrue(a.exists());
        db.p.edit().putBoolean(MediaCache.PHOTO_SYNC,true).putString(MediaCache.SYNC_EPOCH,"new").apply();
        assertFalse(library.syncDeletedPhotos());
        library.rememberPhotoExports(java.util.List.of(first,next,clip),java.util.List.of(deleted,
            Uri.parse("content://media/external/images/media/6"),deleted));
        assertTrue(library.syncDeletedPhotos());
        assertFalse(a.exists());
        assertTrue(b.exists()&&movie.exists()&&local.exists());
        assertEquals(3,db.array("recent").getJSONObject(0).getJSONArray("items").length());
        assertFalse(library.syncDeletedPhotos());
    }
    @Test public void albumUsesOneDirectoryAndKeepsOwnershipChecks(){
        String name="DouCun_1788282000000_1.mp4", plain=name.replace("DouCun_", "DouCunSaved_");
        for(boolean video:new boolean[]{false,true}){
            assertEquals("DCIM/DouCun/",DownloadRemoval.destination(video,true));
            String root=DownloadRemoval.destination(video,false);
            assertTrue(DownloadRemoval.eligible("a","a",video,root,plain));
            assertTrue(DownloadRemoval.eligible("a","a",video,"DCIM/DouCun/",plain));
            assertTrue(DownloadRemoval.eligible("a","a",video,"DCIM/DouCun/",name));
            assertFalse(DownloadRemoval.eligible("a","b",video,"DCIM/DouCun/",name));
            assertFalse(DownloadRemoval.eligible("a","a",video,root,name));
        }
    }
    @Test public void selectedRemovalKeepsOtherMembersOfSameWork()throws Exception{
        class Empty extends android.content.ContentProvider {
            public boolean onCreate(){return true;}
            public String getType(Uri uri){return null;}
            public Uri insert(Uri uri,android.content.ContentValues values){throw new AssertionError();}
            public int update(Uri uri,android.content.ContentValues values,String s,String[] a){throw new AssertionError();}
            public int delete(Uri uri,String s,String[] a){throw new AssertionError();}
            public android.database.Cursor query(Uri uri,String[] p,String s,String[] a,String order){
                return new android.database.MatrixCursor(p);
            }
        }
        Empty empty=new Empty();
        android.content.pm.ProviderInfo info=new android.content.pm.ProviderInfo();info.authority="media";
        empty.attachInfo(db.context,info);
        org.robolectric.shadows.ShadowContentResolver.registerProviderInternal("media",empty);
        File one=media.keep(album("movie1"),"mp4"),two=media.keep(album("movie2"),"mp4");
        Uri a=Uri.parse("doucun://recent/"+one.getName()),b=Uri.parse("doucun://recent/"+two.getName());
        db.record("group","1v",a,true,1,one);
        db.record("group","2v",b,true,1,two);
        DownloadRemoval plan=DownloadRemoval.selected(media,java.util.Collections.singleton(a));
        assertEquals(1,plan.appVideos);assertEquals(0,plan.videos);
        assertTrue(one.exists());assertTrue(two.exists());
        plan.remove(media);
        assertFalse(one.exists());assertTrue(two.exists());
        JSONArray rest=db.array("recent").getJSONObject(0).getJSONArray("items");
        assertEquals(1,rest.length());assertEquals(b.toString(),rest.getJSONObject(0).getString("uri"));
    }
    @Test public void deleteOnlyOwnedUnchangedRowsAndKeepCacheOnFailure()throws Exception{
        class Library extends android.content.ContentProvider {
            boolean changed,fail;
            int deletes;
            public boolean onCreate(){return true;}
            public String getType(Uri uri){return null;}
            public Uri insert(Uri uri,android.content.ContentValues v){throw new AssertionError();}
            public int update(Uri uri,android.content.ContentValues v,String s,String[] a){throw new AssertionError();}
            public android.database.Cursor query(Uri uri,String[] p,String s,String[] a,String o){
                android.database.MatrixCursor cursor=new android.database.MatrixCursor(p);
                if(!uri.toString().contains("/video/"))return cursor;
                String name="DouCun_1788282000000_1.mp4",folder="Movies/DouCun/",owner=db.context.getPackageName();
                cursor.addRow(new Object[]{1,owner,folder,name,100,changed?23:22});
                cursor.addRow(new Object[]{2,"other.app",folder,name,100,22});
                cursor.addRow(new Object[]{3,owner,"Movies/",name,100,22});
                cursor.addRow(new Object[]{4,owner,folder,"holiday.mp4",100,22});
                cursor.addRow(new Object[]{5,null,folder,name,100,22});
                return cursor;
            }
            public int delete(Uri uri,String s,String[] a){
                assertEquals("1",uri.getLastPathSegment());
                assertEquals(db.context.getPackageName(),a[0]);
                assertTrue(s.contains("owner_package_name"));
                if(fail)throw new SecurityException();
                deletes++;return 1;
            }
        }
        Library library=new Library();
        android.content.pm.ProviderInfo info=new android.content.pm.ProviderInfo();info.authority="media";
        library.attachInfo(db.context,info);
        org.robolectric.shadows.ShadowContentResolver.registerProviderInternal("media",library);
        File file=media.keep(album("my movie"),"mp4");
        db.record("work","1v",Uri.EMPTY,true,1,file);
        DownloadRemoval plan=DownloadRemoval.inspect(media);
        assertEquals(1,plan.videos);assertEquals(0,plan.photos);assertEquals(1,plan.appVideos);
        assertEquals(0,library.deletes);assertTrue(file.exists());
        library.changed=true;plan.remove(media);
        assertEquals(0,library.deletes);assertTrue(file.exists());
        library.changed=false;library.fail=true;plan.remove(media);
        assertTrue(file.exists());assertEquals(1,db.array("recent").length());
        library.fail=false;plan.remove(media);
        assertEquals(1,library.deletes);assertFalse(file.exists());
        assertEquals(0,db.array("recent").length());assertEquals(1,db.array("saved").length());
    }
    @Test public void notificationCountsOnlyActualAlbumWrites(){
        assertEquals("已存入 App 3 项",Transfer.notificationMessage(3,0));
        assertEquals("已存入 App 3 项，已存入本地相册 2 项",Transfer.notificationMessage(3,2));
        assertEquals("已存入 App 1 项，已存入本地相册 1 项",Transfer.notificationMessage(1,1));
        assertEquals("未存入APP",Transfer.notificationMessage(0,0));
    }
    @Test public void messageUsesActualAlbumWrites(){
        assertEquals("已存入APP",Transfer.saveMessage(2,0));
        assertEquals("已存入APP，已存入本地相册",Transfer.saveMessage(1,1));
        assertEquals("已存入APP，已存入本地相册 1 项",Transfer.saveMessage(3,1));
        assertEquals("未存入APP",Transfer.saveMessage(0,0));
    }
    @Test public void cachedVideoCanRetryAlbumExport()throws Exception{
        assertTrue(db.shouldExportMedia("1v"));
        assertFalse(db.shouldExportMedia("1m"));
        assertTrue(db.shouldExportMedia("1p"));
        db.p.edit().putBoolean("autoAlbumVideos",false).apply();
        db.record("work","1v",Uri.EMPTY,true,1,media.keep(album("video"),"mp4"));
        assertFalse(db.shouldExportMedia("1v"));
        assertFalse(db.shouldExportMedia("2p"));
        db.p.edit().putBoolean("autoAlbumVideos",true).apply();
        assertTrue(db.shouldExportMedia("1v"));
        media.sweep(true,true,now);
        assertTrue(db.shouldExportMedia("1v"));
    }
    @Test public void exportCreatesOnlyMissingAlbumRows()throws Exception{
        class Album extends android.content.ContentProvider {
            java.util.ArrayList<File> rows=new java.util.ArrayList<>();
            int published;
            public boolean onCreate(){return true;}
            public String getType(Uri uri){return "video/mp4";}
            public android.database.Cursor query(Uri uri,String[] p,String s,String[] a,String o){
                android.database.MatrixCursor result=new android.database.MatrixCursor(p);
                for(int i=0;i<rows.size();i++)if(rows.get(i).exists()&&rows.get(i).length()==Long.parseLong(a[0]))
                    result.addRow(new Object[]{i});
                return result;
            }
            public Uri insert(Uri uri,android.content.ContentValues values){
                assertEquals(Integer.valueOf(1),values.getAsInteger("is_pending"));
                boolean photo=uri.equals(android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI);
                assertEquals(photo?"image/jpeg":"video/mp4",values.getAsString("mime_type"));
                assertTrue(values.getAsString("_display_name").endsWith(photo?".jpg":".mp4"));
                rows.add(new File(db.context.getCacheDir(),"export-"+rows.size()));
                return android.content.ContentUris.withAppendedId(uri,rows.size()-1);
            }
            public android.os.ParcelFileDescriptor openFile(Uri uri,String mode)throws FileNotFoundException{
                if("r".equals(mode))return android.os.ParcelFileDescriptor.open(rows.get((int)android.content.ContentUris.parseId(uri)),
                    android.os.ParcelFileDescriptor.MODE_READ_ONLY);
                return android.os.ParcelFileDescriptor.open(rows.get((int)android.content.ContentUris.parseId(uri)),
                    android.os.ParcelFileDescriptor.MODE_WRITE_ONLY|android.os.ParcelFileDescriptor.MODE_CREATE|android.os.ParcelFileDescriptor.MODE_TRUNCATE);
            }
            public int update(Uri uri,android.content.ContentValues values,String s,String[] a){
                assertEquals(Integer.valueOf(0),values.getAsInteger("is_pending"));published++;return 1;
            }
            public int delete(Uri uri,String s,String[] a){return 1;}
        }
        Album album=new Album();
        android.content.pm.ProviderInfo info=new android.content.pm.ProviderInfo();info.authority="media";
        album.attachInfo(db.context,info);
        org.robolectric.shadows.ShadowContentResolver.registerProviderInternal("media",album);
        {
            Transfer transfer=Robolectric.buildService(Transfer.class).create().get();transfer.db=db;
            File a=transfer.cacheDownload(album("selected"),"video/mp4");
            File b=transfer.cacheDownload(album("another!"),"video/mp4");
            assertEquals(0,album.rows.size());
            JSONObject item=new JSONObject().put("video",true);
            MediaCache.attach(item,a,now);
            assertEquals(1,media.saveToAlbum(java.util.Collections.singletonList(item)));
            assertEquals(1,album.rows.size());assertEquals(1,album.published);
            assertArrayEquals("selected".getBytes("UTF-8"),Files.readAllBytes(album.rows.get(0).toPath()));
            assertTrue(a.exists()&&b.exists());
            JSONObject next=new JSONObject().put("video",true);
            MediaCache.attach(next,b,now);
            java.util.List<JSONObject> both=java.util.Arrays.asList(item,next);
            assertEquals(0,media.saveToAlbum(java.util.Collections.singletonList(item)));
            assertEquals(1,media.saveToAlbum(both));
            assertEquals(2,album.published);
            assertEquals(0,media.saveToAlbum(both));
            assertTrue(album.rows.get(0).delete());
            assertEquals(1,media.saveToAlbum(both));
            java.util.List<JSONObject> gallery=new java.util.ArrayList<>();
            for(int i=1;i<=3;i++){
                File image=media.keep(album("photo-"+i),"jpg");
                JSONObject photo=db.record("gallery",i+"p",Uri.EMPTY,false,0,image);
                gallery.add(photo);
                transfer.autoExport(photo);
            }
            assertEquals(3,transfer.exported);
            assertEquals(6,album.published);
            for(JSONObject photo:gallery)transfer.autoExport(photo);
            assertEquals(3,transfer.exported);
            assertTrue(album.rows.get(4).delete());
            db.p.edit().putBoolean("autoAlbumVideos",false).apply();
            transfer.autoExport(gallery.get(1));
            assertEquals(6,album.published);
            db.p.edit().putBoolean("autoAlbumVideos",true).apply();
            for(JSONObject photo:gallery)transfer.autoExport(photo);
            assertEquals(7,album.published);
            assertEquals(4,transfer.exported);
            assertEquals(0,transfer.exportFailures);

            assertArrayEquals("selected".getBytes("UTF-8"),Files.readAllBytes(album.rows.get(2).toPath()));
        }
    }
    @Test public void mp4IsPreservedForSharingEvenWithoutSystemMimeMap()throws Exception{
        assertEquals("mp4",MediaCache.extension("video/mp4"));
        assertEquals("mp4",MediaCache.extension("VIDEO/MP4; codecs=avc1"));
        assertEquals("video/mp4",MediaCache.mime("MP4"));
        File source=album("video-content");
        File copy=media.keep(source,MediaCache.extension("video/mp4"));
        JSONObject item=new JSONObject().put("video",true);
        MediaCache.attach(item,copy,now);
        assertTrue(source.delete());
        Uri uri=media.forShare(Uri.parse("doucun://recent/"+copy.getName()),item);
        assertTrue(uri.getLastPathSegment().endsWith(".mp4"));
        assertEquals("video/mp4",media.shareMime(uri));
        media.sweep(true,false,now);
        assertFalse(copy.exists());
        assertArrayEquals("video-content".getBytes("UTF-8"),Files.readAllBytes(new File(media.outgoing,uri.getLastPathSegment()).toPath()));
    }
    @Test public void retentionAndStagingSurviveDeletion()throws Exception{
        File source=album("sample");
        File cache=media.keep(source,"mp4");assertNotNull(cache);
        JSONObject item=new JSONObject();MediaCache.attach(item,cache,now);
        assertTrue(source.delete());
        assertEquals(15,media.days());
        for(int d:new int[]{7,15,30}){
            db.p.edit().putInt("cacheDays",d).apply();
            assertEquals(cache,media.find(item,now+d*MediaCache.DAY-1));
            assertNull(media.find(item,now+d*MediaCache.DAY));
        }
        File ready=media.stage(item);
        assertEquals(0L,media.sweep(true,false,now));
        assertFalse(cache.exists());
        assertArrayEquals("sample".getBytes("UTF-8"),Files.readAllBytes(ready.toPath()));
        assertThrows(FileNotFoundException.class,()->media.stage(item));
    }
    @Test public void entireRetentionWindowAndLedger()throws Exception{
        File source=album("data");
        for(int i=0;i<22;i++)db.record("work"+i,"1v",Uri.fromFile(source),true,10,media.keep(source,"mp4"));
        assertEquals(22,db.array("recent").length());
        assertEquals(88L,media.sweep(false,false,now));
        db.record("work21","1v",Uri.fromFile(source),true,10,media.keep(source,"mp4"));
        assertEquals(88L,media.sweep(false,false,now));
        assertEquals(0L,media.sweep(false,false,now+16*MediaCache.DAY));
        assertEquals(22,db.array("recent").length());
        assertEquals(22,db.array("saved").length());
        assertTrue(source.exists());
        media.sweep(true,true,now);
        assertEquals(0,db.array("recent").length());
        assertEquals(22,db.array("saved").length());
    }
    @Test public void limitEvictsOldestCopiesButKeepsHistory()throws Exception{
        assertEquals(1,media.limitGB());
        for(int size:new int[]{5,10,1}){
            db.p.edit().putInt("cacheGB",size).apply();
            assertEquals(size,media.limitGB());
        }
        File source=album("abcd");
        File first=media.keep(source,"mp4"),second=media.keep(source,"mp4"),last=media.keep(source,"mp4");
        db.record("a","1v",Uri.fromFile(source),true,1,first);
        db.record("b","1v",Uri.fromFile(source),true,1,second);
        db.record("a","2v",Uri.fromFile(source),true,1,last);
        JSONArray groups=db.array("recent");
        groups.getJSONObject(0).getJSONArray("items").getJSONObject(0).put("cachedAt",now-1000);
        db.p.edit().putString("recent",groups.toString()).apply();
        assertEquals(8,media.sweep(false,false,now,8));
        assertFalse(first.exists());assertTrue(second.exists());assertTrue(last.exists());
        assertEquals(2,db.array("recent").length());
        assertEquals(0,media.sweep(true,false,now));
        assertTrue(source.exists());assertEquals(2,db.array("recent").length());
    }
    @Test public void cacheWinsAndMissingCopyFallsBackToAlbum()throws Exception{
        File source=album("abcd"),copy=media.keep(source,"jpg");
        JSONObject item=new JSONObject();MediaCache.attach(item,copy,now);
        assertEquals("content",media.forShare(Uri.fromFile(source),item).getScheme());
        item.put("cache","../"+source.getName());
        assertNull(media.find(item,now));
        assertEquals(Uri.fromFile(source),media.forShare(Uri.fromFile(source),item));
        source.delete();
        assertThrows(FileNotFoundException.class,()->media.forShare(Uri.fromFile(source),item));
        db.p.edit().putBoolean("history",false).apply();
        assertNotNull(media.keep(album("another"),"mp4"));
        assertThrows(FileNotFoundException.class,()->media.saveToAlbum(java.util.Collections.singletonList(item)));
    }
}
