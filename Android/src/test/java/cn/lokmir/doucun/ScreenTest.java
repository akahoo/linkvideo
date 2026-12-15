package cn.lokmir.doucun;

import android.view.*;
import android.widget.*;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.annotation.Config;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk=34,qualifiers="w360dp-h800dp-night")
public class ScreenTest {
    View find(View v,String text){
        if(v instanceof TextView t && t.getText().toString().startsWith(text))return t;
        if(v instanceof ViewGroup group)for(int i=0;i<group.getChildCount();i++){
            View match=find(group.getChildAt(i),text);
            if(match!=null)return match;
        }
        return null;
    }
    void layout(Main a){
        int w=(int)(360*a.getResources().getDisplayMetrics().density);
        a.root.measure(View.MeasureSpec.makeMeasureSpec(w,View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(a.dp(800),View.MeasureSpec.EXACTLY));
        a.root.layout(0,0,w,a.dp(800));
    }
    @Test public void settingsAndHome(){
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            layout(a);
            for(String t:new String[]{"保存到相册","分享 ›"}){
                View card=(View)find(a.body,t).getParent();
                assertTrue(card.getHeight()>=a.dp(140)&&card.getWidth()>0);
            }
            String[] check={"回到 App 时自动保存","同时保存动态片段","显示模式","显示最近保存","自动记录失败","设置软件权限"};
            for(int n=0;n<check.length;n++){
                a.show("设置");layout(a);
                View tile=(View)find(a.body,a.topics[n]+" ›").getParent();
                assertTrue(tile.getHeight()>=a.dp(140)&&tile.getWidth()>0);
                assertTrue(tile.performClick());layout(a);
                assertEquals(a.topics[n],a.page);
                assertTrue(find(a.body,check[n]).getHeight()>0);
            }
            a.show("保存设置");
            find(a.body,"回到 App 时自动保存").performClick();
            assertFalse(new Store(a).on("auto"));
        }
    }
}
