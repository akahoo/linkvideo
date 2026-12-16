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
        assertEquals(20,db.array("recent").length());
        assertEquals(22,db.array("saved").length());
        assertTrue(source.exists());
        media.sweep(true,true,now);
        assertEquals(0,db.array("recent").length());
        assertEquals(22,db.array("saved").length());
    }
    @Test public void originalsWinAndUnsafeReferencesFail()throws Exception{
        File source=album("abcd"),copy=media.keep(source,"jpg");
        JSONObject item=new JSONObject();MediaCache.attach(item,copy,now);
        assertEquals(Uri.fromFile(source),media.forShare(Uri.fromFile(source),item));
        item.put("cache","../"+source.getName());
        assertNull(media.find(item,now));
        db.p.edit().putBoolean("history",false).apply();
        assertNull(media.keep(source,"mp4"));
    }
}
