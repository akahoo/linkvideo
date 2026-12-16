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
        db.p.edit().clear().commit();
        media=new MediaCache(db);now=System.currentTimeMillis();
        media.sweep(true,true,now);
    }
    File album(String value)throws Exception{
        File source=File.createTempFile("example",".mp4",db.context.getCacheDir());
        Files.write(source.toPath(),value.getBytes("UTF-8"));
        return source;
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
